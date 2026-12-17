import AppKit
import CoreServices
import Security

/// 可跨线程传递的应用元数据。图标 NSImage 不放在这里，避免后台扫描携带 UI 对象。
struct InstalledApplication: Identifiable, Sendable {
    let id: String
    let url: URL
    let name: String
    let searchTerms: String
    let localizedNames: [String: String]
    let sortName: String
    /// Apple 自带应用优先显示；安装日期用于第三方应用的默认顺序。
    let isAppleApplication: Bool
    let installationDate: Date?
    let category: ApplicationCategory?
    /// 用户应用目录中的第一层子目录；启动器目前只支持一层文件夹。
    let userDirectory: String?

    init(id: String, url: URL, name: String, searchTerms: String, isAppleApplication: Bool = false, installationDate: Date? = nil, category: ApplicationCategory? = nil, userDirectory: String? = nil, localizedNames: [String: String] = [:], sortName: String? = nil) {
        self.id = id
        self.url = url
        self.name = name
        self.searchTerms = searchTerms
        self.localizedNames = localizedNames
        self.sortName = sortName ?? name
        self.isAppleApplication = isAppleApplication
        self.installationDate = installationDate
        self.category = category
        self.userDirectory = userDirectory
    }

    func localized(for language: InterfaceLanguage) -> Self {
        Self(id: id, url: url, name: localizedNames[language.rawValue] ?? sortName, searchTerms: searchTerms,
             isAppleApplication: isAppleApplication, installationDate: installationDate, category: category,
             userDirectory: userDirectory, localizedNames: localizedNames, sortName: sortName)
    }

    func matches(_ query: String) -> Bool {
        let words = Self.normalize(query).split(whereSeparator: { $0.isWhitespace })
        return words.allSatisfy { searchTerms.contains($0) }
    }

    static func normalize(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current).lowercased()
    }

    static func precedes(_ left: Self, _ right: Self, installationDates: [String: Date] = [:]) -> Bool {
        if left.isAppleApplication != right.isAppleApplication { return left.isAppleApplication }
        if !left.isAppleApplication {
            // 日期缺失排在已知日期后；ID 兜底使同名同日期应用也有稳定顺序。
            let leftDate = installationDates[left.id] ?? left.installationDate ?? .distantFuture
            let rightDate = installationDates[right.id] ?? right.installationDate ?? .distantFuture
            if leftDate != rightDate { return leftDate < rightDate }
        }
        let result = left.sortName.localizedStandardCompare(right.sortName)
        return result == .orderedSame ? left.id < right.id : result == .orderedAscending
    }
}

/// 类似 Java 枚举。分类依据应用自己声明的标准类别；未声明类别的普通应用直接放在主网格。
enum ApplicationCategory: String, Codable, Sendable {
    case utilities = "工具"
    case games = "游戏"
    case other = "其它"
    case edge = "Edge"
    case chrome = "Chrome"

    func title(using localizer: Localizer) -> String {
        switch self {
        case .utilities: return localizer.text(.utilitiesCategory)
        case .games: return localizer.text(.gamesCategory)
        case .other: return localizer.text(.otherCategory)
        case .edge, .chrome: return rawValue
        }
    }

    var isBrowserFolder: Bool { self == .edge || self == .chrome }

    static func browserFolder(in path: String) -> Self? {
        // 使用来源目录而不是 bundle ID 前缀识别，避免把 Edge/Chrome 浏览器本体也归进网页应用文件夹。
        let parents = URL(fileURLWithPath: path).deletingLastPathComponent().pathComponents.reversed()
        for component in parents {
            switch component.lowercased() {
            case "edge apps.localized", "edge apps": return .edge
            case "chrome apps.localized", "chrome apps": return .chrome
            default: continue
            }
        }
        return nil
    }

    static func from(bundleCategory: String?, path: String, isApple: Bool, bundleID: String) -> Self? {
        if let browser = browserFolder(in: path) { return browser }
        let value = bundleCategory?.lowercased() ?? ""
        // App Store 游戏类别既有 games，也有 board-games、role-playing-games 等子类别。
        if value.hasPrefix("public.app-category."), value == "public.app-category.games" || value.hasSuffix("-games") {
            return .games
        }
        if isApple {
            // 系统自带 Utilities 放进原版常见的“其它”，App Store、设置、快捷指令等常用应用留在主网格。
            return path.contains("/Utilities/") || bundleID == "com.apple.helpviewer" ? .other : nil
        }
        if value == "public.app-category.utilities" || value == "public.app-category.developer-tools" || path.contains("/Utilities/") {
            return .utilities
        }
        let parent = URL(fileURLWithPath: path).deletingLastPathComponent().lastPathComponent.lowercased()
        if ["工具", "utilities", "tools"].contains(parent) { return .utilities }
        if ["游戏", "games"].contains(parent) { return .games }
        if ["其它", "其他", "other"].contains(parent) { return .other }
        return nil
    }
}

struct CatalogSnapshot: Sendable {
    let applications: [InstalledApplication]
    var inaccessibleRoots: [String] = []
}

enum ApplicationCatalog {
    // 同一 bundle ID 多处安装时优先使用用户目录，再使用公共目录；不重复展示同一应用。
    static let roots = [
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications"),
        URL(fileURLWithPath: "/Applications"),
        URL(fileURLWithPath: "/System/Applications")
    ]

    /// 文件遍历和 Bundle 读取会阻塞线程，调用方必须放到后台任务中；不需要额外系统权限。
    static func scan(roots: [URL] = ApplicationCatalog.roots, includeFinder: Bool = true) -> CatalogSnapshot {
        var applications: [String: InstalledApplication] = [:]
        var inaccessibleRoots = Set<String>()
        let keys: [URLResourceKey] = [.localizedNameKey, .isDirectoryKey]

        func addApplication(at rawURL: URL, userRoot: URL? = nil) {
            let url = rawURL.resolvingSymlinksInPath().standardizedFileURL
            guard let bundle = Bundle(url: url) else { return }
            let info = bundle.infoDictionary ?? [:]
            // LSUIElement 只表示不显示 Dock 图标，仍可能是用户主动启动的完整应用（例如 Window Switcher）。
            // 只有明确声明为后台进程的 bundle 才不应出现在启动器中。
            guard !boolean(info["LSBackgroundOnly"]),
                  !AppIdentity.isLauncher(bundleIdentifier: bundle.bundleIdentifier) else { return }
            let id = bundle.bundleIdentifier ?? url.path
            guard applications[id] == nil else { return }

            let fileName = (try? url.resourceValues(forKeys: [.localizedNameKey]).localizedName) ?? url.lastPathComponent
            let name = [info["CFBundleDisplayName"] as? String, info["CFBundleName"] as? String, fileName, url.deletingPathExtension().lastPathComponent]
                .compactMap { $0.map(cleanName) }.first { !$0.isEmpty } ?? url.lastPathComponent
            let localizedNames = localizedApplicationNames(in: bundle)
            let names = [name, fileName, url.deletingPathExtension().lastPathComponent, info["CFBundleName"] as? String ?? ""] + Array(localizedNames.values)
            let terms = names.flatMap { value -> [String] in
                let latin = value.applyingTransform(.toLatin, reverse: false) ?? value
                let initials = latin.split(whereSeparator: { $0.isWhitespace }).compactMap(\.first).map(String.init).joined()
                return [value, latin, latin.replacingOccurrences(of: " ", with: ""), initials]
            }
            let resourceValues = try? url.resourceValues(forKeys: [.addedToDirectoryDateKey, .creationDateKey])
            // 优先使用加入当前应用目录的日期；旧应用可能没有此属性，再使用 bundle 创建时间。
            // 更新应用会替换 bundle，Layout 首次记录后按 ID 保留日期，避免更新导致顺序跳动。
            let installationDate = resourceValues?.addedToDirectoryDate ?? resourceValues?.creationDate
            let isApple = isAppleApplication(at: url, bundleID: id)
            // 原路径保留浏览器目录来源，符号链接解析后仍可正确归组。
            let category = ApplicationCategory.browserFolder(in: rawURL.path)
                ?? ApplicationCategory.from(bundleCategory: info["LSApplicationCategoryType"] as? String, path: url.path, isApple: isApple, bundleID: id)
            var userDirectory: String?
            if let userRoot, category?.isBrowserFolder != true {
                let rootComponents = userRoot.standardizedFileURL.pathComponents
                let components = rawURL.standardizedFileURL.pathComponents
                if components.starts(with: rootComponents), components.count > rootComponents.count + 1 {
                    userDirectory = components[rootComponents.count]
                    if userDirectory?.hasSuffix(".localized") == true { userDirectory = String(userDirectory!.dropLast(".localized".count)) }
                }
            }
            applications[id] = InstalledApplication(id: id, url: url, name: name, searchTerms: InstalledApplication.normalize(terms.joined(separator: " ")), isAppleApplication: isApple, installationDate: installationDate, category: category, userDirectory: userDirectory, localizedNames: localizedNames)
        }

        for root in roots {
            guard FileManager.default.fileExists(atPath: root.path) else { continue }
            guard let iterator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, _ in
                inaccessibleRoots.insert(root.path)
                return true
            }) else { inaccessibleRoots.insert(root.path); continue }
            for case let url as URL in iterator {
                if url.pathExtension.lowercased() == "app" {
                    let userRoot = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").standardizedFileURL
                    addApplication(at: url, userRoot: root.standardizedFileURL == userRoot ? root : nil)
                    iterator.skipDescendants()
                }
            }
        }
        if includeFinder { addApplication(at: URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")) }
        let sorted = applications.values.sorted { InstalledApplication.precedes($0, $1) }
        return CatalogSnapshot(applications: sorted, inaccessibleRoots: inaccessibleRoots.sorted())
    }

    private static func cleanName(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasSuffix(".app") ? String(trimmed.dropLast(4)) : trimmed
    }

    private static func localizedApplicationNames(in bundle: Bundle) -> [String: String] {
        guard let resources = bundle.resourceURL else { return [:] }
        // 系统应用常用 InfoPlist.loctable；第三方应用通常使用各语言目录中的 InfoPlist.strings。
        let tableURL = resources.appendingPathComponent("InfoPlist.loctable")
        let table = (try? Data(contentsOf: tableURL)).flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) } as? [String: [String: String]] ?? [:]
        let supportedLanguages = Set(["zh-hans", "zh-cn", "zh-sg", "zh", "en", "en-us", "en-gb"])
        let directories = ((try? FileManager.default.contentsOfDirectory(at: resources, includingPropertiesForKeys: nil)) ?? [])
            .filter { directory in
                guard directory.pathExtension.lowercased() == "lproj" else { return false }
                let language = directory.deletingPathExtension().lastPathComponent.lowercased().replacingOccurrences(of: "_", with: "-")
                return supportedLanguages.contains(language)
            }
        var values = table
        for directory in directories where directory.pathExtension.lowercased() == "lproj" {
            let stringsURL = directory.appendingPathComponent("InfoPlist.strings")
            guard let data = try? Data(contentsOf: stringsURL),
                  let strings = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: String] else { continue }
            values[directory.deletingPathExtension().lastPathComponent, default: [:]].merge(strings) { _, new in new }
        }
        var result: [String: String] = [:]
        for (language, choices) in [(InterfaceLanguage.simplifiedChinese, ["zh-hans", "zh-cn", "zh-sg", "zh"]), (.english, ["en", "en-us", "en-gb"])] {
            for choice in choices {
                guard let entry = values.first(where: { $0.key.lowercased().replacingOccurrences(of: "_", with: "-") == choice })?.value else { continue }
                if let name = [entry["CFBundleDisplayName"], entry["CFBundleName"]]
                    .compactMap({ $0.map(cleanName) }).first(where: { !$0.isEmpty }) {
                    result[language.rawValue] = name
                    break
                }
            }
        }
        return result
    }

    private static func isAppleApplication(at url: URL, bundleID: String) -> Bool {
        if url.path.hasPrefix("/System/Applications/") || url.path.hasPrefix("/System/Library/CoreServices/") { return true }
        guard bundleID.hasPrefix("com.apple.") else { return false }
        // /Applications 下也有 Apple 下载的软件；核对 Apple 签名，避免仅靠可自定义的 bundle ID 判断。
        var code: SecStaticCode?
        var requirement: SecRequirement?
        let flags = SecCSFlags(rawValue: 0)
        guard SecStaticCodeCreateWithPath(url as CFURL, flags, &code) == errSecSuccess,
              SecRequirementCreateWithString("anchor apple" as CFString, flags, &requirement) == errSecSuccess,
              let code, let requirement else { return false }
        return SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSBasicValidateOnly), requirement) == errSecSuccess
    }

    private static func boolean(_ value: Any?) -> Bool {
        if let number = value as? NSNumber { return number.boolValue }
        if let string = value as? String { return ["true", "yes", "1"].contains(string.lowercased()) }
        return false
    }
}

/// AppKit 图标只能在主线程读取，NSCache 会在系统内存紧张时自动释放缓存。
@MainActor
final class ApplicationIcons {
    private let cache = NSCache<NSString, NSImage>()

    func image(for application: InstalledApplication) -> NSImage {
        let key = application.url.path as NSString
        if let image = cache.object(forKey: key) { return image }
        let image = NSWorkspace.shared.icon(forFile: application.url.path)
        cache.setObject(image, forKey: key)
        return image
    }

    func clear() { cache.removeAllObjects() }
}

/// FSEvents 递归监听目录，覆盖浏览器网页应用及其他子文件夹；扫描仍由 Model 做防抖。
final class ApplicationDirectoryWatcher {
    private let roots: [String]
    private let didChange: () -> Void
    private var stream: FSEventStreamRef?
    private var watchedPaths: Set<String> = []

    init(roots: [URL] = ApplicationCatalog.roots, didChange: @escaping () -> Void) {
        // FSEvents 返回物理路径（如 /private/var）；不存在的目录也需先解析其现有父目录。
        self.roots = roots.map { Self.canonicalPath($0.standardizedFileURL.path) }
        self.didChange = didChange
        startWatching()
    }

    private func startWatching() {
        // 尚不存在的应用目录先监听最近的现有父目录，创建后会重新建立监听。
        let paths = Set(roots.map { root in
            var existing = root
            while !FileManager.default.fileExists(atPath: existing) && existing != "/" {
                existing = (existing as NSString).deletingLastPathComponent
            }
            return existing
        })
        guard !paths.isEmpty else { return }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        guard let newStream = FSEventStreamCreate(kCFAllocatorDefault, { _, info, count, rawPaths, flags, _ in
            guard let info else { return }
            let watcher = Unmanaged<ApplicationDirectoryWatcher>.fromOpaque(info).takeUnretainedValue()
            let paths = Unmanaged<CFArray>.fromOpaque(rawPaths).takeUnretainedValue() as NSArray
            var relevant = false
            var restart = false
            for index in 0..<count {
                guard let path = paths[index] as? String else { continue }
                let eventFlags = flags[index]
                if eventFlags & UInt32(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped) != 0 { relevant = true }
                for rootPath in watcher.roots {
                    if path == rootPath || path.hasPrefix(rootPath + "/") || rootPath.hasPrefix(path + "/") {
                        relevant = true
                        if eventFlags & UInt32(kFSEventStreamEventFlagRootChanged) != 0 ||
                            (path == rootPath && !watcher.watchedPaths.contains(rootPath) && FileManager.default.fileExists(atPath: rootPath)) { restart = true }
                    }
                }
            }
            if relevant { watcher.didChange() }
            if restart {
                // 不在回调中释放当前流；等回调结束后重新选择存在的监听目录。
                DispatchQueue.main.async { [weak watcher] in watcher?.restartWatching() }
            }
        }, &context, Array(paths) as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.3,
           UInt32(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot)) else { return }
        FSEventStreamSetDispatchQueue(newStream, .main)
        if FSEventStreamStart(newStream) { stream = newStream; watchedPaths = paths }
        else { FSEventStreamInvalidate(newStream); FSEventStreamRelease(newStream) }
    }

    private func restartWatching() {
        stopWatching()
        startWatching()
        // 重建监听期间可能有新的文件变化，补一次防抖扫描。
        didChange()
    }

    private func stopWatching() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
        watchedPaths = []
    }

    private static func canonicalPath(_ path: String) -> String {
        if let resolved = realpath(path, nil) {
            defer { free(resolved) }
            return String(cString: resolved)
        }
        let parent = (path as NSString).deletingLastPathComponent
        guard parent != path else { return path }
        return (canonicalPath(parent) as NSString).appendingPathComponent((path as NSString).lastPathComponent)
    }

    deinit { stopWatching() }
}
