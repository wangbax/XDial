import Foundation
import Security
import Libbox

struct ManagedRule: Codable, Identifiable, Sendable {
    var id = "rule-" + UUID().uuidString
    var name = ""
    var domains: [String]?
    var cidrs: [String]?
}

struct LocalPlan: Codable, Sendable {
    var lines: [Line] = []
    var scenarios: [Scenario] = []
    var preferred = ""
    var regions: [String:String] = [:]
    var officeIDs: [String]?
    var rules: [ManagedRule]?
    var custom: [ManagedRule]?

    var socks: [Line] { lines.filter { $0.type == "socks" } }
    var availableRules: [ManagedRule] { (rules ?? []) + (custom ?? []) }
    var directID: String { lines.first { $0.type == "direct" }?.id ?? "" }

    func importedName(for line: Line) -> String {
        // Imported tags are untrusted. Keep credentials and bare endpoints
        // out of the labels shown in the menu bar and saved in the plan.
        let tag = line.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let sensitive = [line.socksUsername, line.socksPassword, line.socksServer]
            .contains { !$0.isEmpty && tag.contains($0) }
        let base = tag.isEmpty || sensitive || tag.contains("://") || tag.contains("@")
            || tag.rangeOfCharacter(from: .controlCharacters) != nil ? "SOCKS5" : tag
        var name = base
        var suffix = 1
        while lines.contains(where: { $0.name == name }) {
            suffix += 1
            name = "\(base) · \(suffix)"
        }
        return name
    }

    // Infer the office only from the original preset. Personal Wi-Fi scenes
    // added later must opt into the office-specific Gemini and Claude policy.
    mutating func resolveScenes(_ runtime: LibboxLocalWorkspace) throws -> [CompanyScenario] {
        var scenes = try JSONDecoder().decode([CompanyScenario].self, from: Data(runtime.choices().utf8))
        guard !scenes.isEmpty else { throw ConfigurationError.invalid }
        if let officeIDs {
            for i in scenes.indices { scenes[i].office = officeIDs.contains(scenes[i].id) }
        } else {
            officeIDs = scenes.filter(\.isOffice).map(\.id)
        }
        return scenes
    }

    func regionList(_ id: String) -> [String] { regions.filter { $0.value == id }.keys.sorted() }
    func line(_ id: String) -> Line? { lines.first { $0.id == id } }
    func usedBy(_ id: String) -> [String] {
        scenarios.filter { $0.defaultLineID == id || $0.bindings.contains { $0.lineID == id } }.map(\.name)
    }

    static func template(_ directory: String) throws -> Self {
        var error: NSError?
        let raw = LibboxLocalWorkspaceTemplate(directory, &error)
        guard error == nil else { throw ConfigurationError.invalid }
        return try JSONDecoder().decode(Self.self, from: Data(raw.utf8))
    }

    func compile(_ directory: String) throws -> LibboxLocalWorkspace {
        let raw = String(decoding: try JSONEncoder().encode(self), as: UTF8.self)
        var error: NSError?
        guard let workspace = LibboxNewLocalWorkspace(directory, raw, &error) else {
            throw ConfigurationError.validation(error?.localizedDescription ?? "")
        }
        return workspace
    }
}

enum ConfigurationError: LocalizedError {
    case invalid, keychain, storage, validation(String)
    var errorDescription: String? {
        switch self {
        case .keychain: "无法访问 XDial 钥匙串，请允许访问后重试。"
        case .storage: "本机配置未能保存，请检查磁盘和目录权限。"
        case .invalid: "无法读取配置或预置规则。原文件已保留。"
        case .validation(let reason): reason.contains(where: { !$0.isASCII }) ? reason : "请检查线路、场景和规则引用。"
        }
    }
}

protocol LocalSecrets: Sendable {
    func add(_ data: Data, id: String) throws
    func read(_ id: String) throws -> Data
    func remove(_ id: String)
}

struct LocalKeychain: LocalSecrets {
    private func query(_ id: String) -> [String:Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.wangbax.xdial.local.socks",
         kSecAttrAccount as String: id]
    }
    func add(_ data: Data, id: String) throws {
        var q = query(id)
        q[kSecAttrLabel as String] = "XDial · SOCKS5"
        q[kSecValueData as String] = data
        guard SecItemAdd(q as CFDictionary, nil) == errSecSuccess else { throw ConfigurationError.keychain }
    }
    func read(_ id: String) throws -> Data {
        var q = query(id)
        q[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess, let data = result as? Data else {
            throw ConfigurationError.keychain
        }
        return data
    }
    func remove(_ id: String) { SecItemDelete(query(id) as CFDictionary) }
}

// Credentials never enter the JSON document. Create new Keychain records before
// publishing the file and retire replaced records only after its atomic rename.
struct LocalConfigurationStore: Sendable {
    private struct Login: Codable, Equatable {
        let id, host, username, password: String
        let port: Int
        init(_ line: Line) {
            id = line.id; host = line.socksServer; port = line.socksPort
            username = line.socksUsername; password = line.socksPassword
        }
    }
    private struct Document: Codable {
        let version: Int
        var plan: LocalPlan
        var accounts: [String:String]
    }
    var directory = URL.applicationSupportDirectory.appending(path: "XDial Personal/Configuration")
    var secrets: any LocalSecrets = LocalKeychain()
    private var file: URL { directory.appending(path:"workspace.json") }

    private func existing() throws -> Document? {
        guard FileManager.default.fileExists(atPath:file.path) else { return nil }
        guard let doc = try? JSONDecoder().decode(Document.self, from: Data(contentsOf:file)),
              doc.version == 1 else { throw ConfigurationError.invalid }
        return doc
    }

    func load(template: LocalPlan) throws -> LocalPlan {
        guard let doc = try existing() else { return template }
        var plan = doc.plan
        plan.rules = template.rules
        for i in plan.lines.indices {
            let line = plan.lines[i]
            guard line.socksPassword.isEmpty && line.socksUsername.isEmpty else { throw ConfigurationError.invalid }
            guard let key = doc.accounts[line.id] else { continue }
            let data = try secrets.read(key)
            guard let login = try? JSONDecoder().decode(Login.self, from: data), line.type == "socks",
                  login.id == line.id, login.host == line.socksServer, login.port == line.socksPort else {
                throw ConfigurationError.invalid
            }
            plan.lines[i].socksUsername = login.username
            plan.lines[i].socksPassword = login.password
        }
        return plan
    }

    func save(_ plan: LocalPlan, replacing previous: LocalPlan) throws {
        let old = try existing()?.accounts ?? [:]
        var document = Document(version: 1, plan: plan, accounts: [:])
        document.plan.rules = nil
        var inserted = [String]()
        do {
            for (i,line) in plan.lines.enumerated() {
                // Project editable fields instead of persisting imported protocol options.
                document.plan.lines[i] = Line(id:line.id, name:line.name, type:line.type,
                                             vpnServer:line.vpnServer, socksServer:line.socksServer, socksPort:line.socksPort)
                guard line.type == "socks", !line.socksPassword.isEmpty else { continue }
                let login = Login(line)
                if let key = old[line.id], let prior = previous.line(line.id), Login(prior) == login {
                    document.accounts[line.id] = key
                } else {
                    let key = UUID().uuidString
                    try secrets.add(JSONEncoder().encode(login), id:key)
                    inserted.append(key)
                    document.accounts[line.id] = key
                }
            }
            let fm = FileManager.default
            try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes:[.posixPermissions:0o700])
            try fm.setAttributes([.posixPermissions:0o700], ofItemAtPath:directory.path)
            let data = try JSONEncoder().encode(document)
            let temp = directory.appending(path: UUID().uuidString)
            defer { try? fm.removeItem(at:temp) }
            guard fm.createFile(atPath:temp.path, contents:data, attributes:[.posixPermissions:0o600]),
                  rename(temp.path, file.path) == 0 else { throw ConfigurationError.storage }
        } catch {
            inserted.forEach(secrets.remove)
            throw error as? ConfigurationError ?? ConfigurationError.storage
        }
        for key in Set(old.values).subtracting(document.accounts.values) { secrets.remove(key) }
    }
}
