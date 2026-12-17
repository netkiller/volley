//
//  EnglishLexiconManager.swift
//  volley
//
//  Built-in developer & technical English prediction lexicons (SQL, Linux, DevOps,
//  Java, Python, Rust, Go, Swift, JS/TS, C/C++) plus local custom English wordlist import.
//

import Combine
import Foundation
import os

struct EnglishDomainPackInfo: Identifiable, Equatable {
    let id: String
    let name: String
    let icon: String
    let summary: String
    let sampleWords: [String]
    let entryCount: Int
    let isBuiltIn: Bool
    let fileName: String?
}

struct EnglishLexiconSearchResult: Equatable {
    let term: String
    let packName: String
}

struct EnglishLexiconTabInfo: Identifiable, Equatable {
    let id: String
    let shortTitle: String
    let fullName: String
    let icon: String
}

/// Parser for custom English / code / command wordlists (`.txt`, `.tsv`, `.csv`).
/// Supports one term per line (including multi-word SQL/CLI phrases like `SELECT * FROM`,
/// `grep -rn`, `std::vector`, `println!`), `#` comments, and optional tab/comma weight column.
public nonisolated enum EnglishLexiconFileParser {
    public static func parse(content: String) -> [String] {
        let lines = content.components(separatedBy: .newlines)
        var terms: [String] = []
        var seen = Set<String>()

        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.hasPrefix("#") || trimmed.hasPrefix("//") {
                continue
            }

            let candidate: String
            if let tabIdx = trimmed.firstIndex(of: "\t") {
                candidate = String(trimmed[..<tabIdx]).trimmingCharacters(in: .whitespaces)
            } else if let commaIdx = trimmed.firstIndex(of: ","),
                      !trimmed.contains(" ") {
                candidate = String(trimmed[..<commaIdx]).trimmingCharacters(in: .whitespaces)
            } else {
                candidate = trimmed
            }

            guard candidate.count >= 2, candidate.count <= 48 else { continue }
            guard candidate.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value < 127 }) else { continue }
            guard candidate.contains(where: { $0.isLetter }) else { continue }

            let key = candidate.lowercased()
            if seen.insert(key).inserted {
                terms.append(candidate)
            }
        }
        return terms
    }
}

final class EnglishLexiconManager: ObservableObject {
    static let shared = EnglishLexiconManager()
    private static let logger = Logger(subsystem: "cn.netkiller.inputmethod.volley", category: "EnglishLexicon")
    private static let enabledKey = "volley.enabledEnglishLexiconPackIDs"

    struct BuiltInPackSpec {
        let id: String
        let name: String
        let icon: String
        let summary: String
        let terms: [String]
    }

    @Published private(set) var builtInPacks: [EnglishDomainPackInfo] = []
    @Published private(set) var customPacks: [EnglishDomainPackInfo] = []
    @Published private(set) var enabledPackIDs: Set<String> = []
    @Published private(set) var activeTermCount: Int = 0
    @Published var lastStatusMessage: String? = nil

    private var entriesByPackID: [String: [String]] = [:]
    private weak var attachedPredictor: EnglishWordPredictor?
    private let defaults: UserDefaults

    static var customLexiconsDirectoryURL: URL {
        let fm = FileManager.default
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("Volley", isDirectory: true)
            .appendingPathComponent("en_lexicons", isDirectory: true)
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        loadBuiltInPacks()
        loadCustomPacksFromDisk()

        if let saved = defaults.stringArray(forKey: Self.enabledKey) {
            enabledPackIDs = Set(saved.filter { entriesByPackID[$0] != nil })
        } else {
            // Default: SQL & Linux ready out of the box can be toggled freely; start clean or enable none?
            // Keep consistent with Chinese domain lexicons (user enables what they need, or toggle all with 1 click).
            enabledPackIDs = []
        }

        rebuildPredictorDomainTerms()
    }

    func attach(predictor: EnglishWordPredictor) {
        attachedPredictor = predictor
        rebuildPredictorDomainTerms()
    }

    // MARK: - Toggle & Management

    func isEnabled(_ packID: String) -> Bool {
        enabledPackIDs.contains(packID)
    }

    func setEnabled(_ packID: String, enabled: Bool) {
        guard entriesByPackID[packID] != nil else { return }
        if enabled {
            enabledPackIDs.insert(packID)
        } else {
            enabledPackIDs.remove(packID)
        }
        persistEnabledIDs()
        rebuildPredictorDomainTerms()
    }

    func enableAllBuiltIn() {
        for pack in builtInPacks {
            enabledPackIDs.insert(pack.id)
        }
        persistEnabledIDs()
        rebuildPredictorDomainTerms()
    }

    func disableAllBuiltIn() {
        for pack in builtInPacks {
            enabledPackIDs.remove(pack.id)
        }
        persistEnabledIDs()
        rebuildPredictorDomainTerms()
    }

    /// Compact category tabs for the expanded English prediction panel (SQL, Linux, DevOps, Java, Python, ... + custom packs).
    func panelTabs() -> [EnglishLexiconTabInfo] {
        let shortNames: [String: String] = [
            "en_sql": "SQL",
            "en_linux": "Linux",
            "en_devops": "DevOps",
            "en_java": "Java",
            "en_python": "Python",
            "en_rust": "Rust",
            "en_go": "Go",
            "en_swift": "Swift",
            "en_js_ts": "JS/TS",
            "en_cpp": "C/C++"
        ]
        var tabs: [EnglishLexiconTabInfo] = builtInPacks.map { pack in
            EnglishLexiconTabInfo(
                id: pack.id,
                shortTitle: shortNames[pack.id] ?? pack.name,
                fullName: pack.name,
                icon: pack.icon
            )
        }
        for pack in customPacks {
            tabs.append(
                EnglishLexiconTabInfo(
                    id: pack.id,
                    shortTitle: String(pack.name.prefix(8)),
                    fullName: pack.name,
                    icon: pack.icon
                )
            )
        }
        return tabs
    }

    /// Returns terms in the given pack, prioritizing prefix and substring matches for `typedPrefix`.
    func terms(forPackID packID: String, matchingPrefix typedPrefix: String = "") -> [String] {
        guard let allTerms = entriesByPackID[packID], !allTerms.isEmpty else {
            return []
        }
        let query = typedPrefix.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else {
            return allTerms
        }

        var prefixMatches: [String] = []
        var containsMatches: [String] = []
        var others: [String] = []
        prefixMatches.reserveCapacity(16)
        containsMatches.reserveCapacity(16)
        others.reserveCapacity(allTerms.count)

        for term in allTerms {
            let lower = term.lowercased()
            if lower.hasPrefix(query) {
                prefixMatches.append(term)
            } else if lower.contains(query) {
                containsMatches.append(term)
            } else {
                others.append(term)
            }
        }
        return prefixMatches + containsMatches + others
    }

    func searchTerms(query: String, limit: Int = 20) -> [EnglishLexiconSearchResult] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return [] }

        var results: [EnglishLexiconSearchResult] = []
        var seen = Set<String>()
        let allPacks = builtInPacks + customPacks

        // Prefix matches first, then substring matches
        for pack in allPacks {
            guard let terms = entriesByPackID[pack.id] else { continue }
            for term in terms {
                let lower = term.lowercased()
                if lower.hasPrefix(q), seen.insert("\(pack.id)\u{0000}\(lower)").inserted {
                    results.append(EnglishLexiconSearchResult(term: term, packName: pack.name))
                    if results.count >= limit { return results }
                }
            }
        }
        for pack in allPacks {
            guard let terms = entriesByPackID[pack.id] else { continue }
            for term in terms {
                let lower = term.lowercased()
                if lower.contains(q), seen.insert("\(pack.id)\u{0000}\(lower)").inserted {
                    results.append(EnglishLexiconSearchResult(term: term, packName: pack.name))
                    if results.count >= limit { return results }
                }
            }
        }
        return results
    }

    // MARK: - Custom English Lexicon Import & Deletion

    @discardableResult
    func importCustomLexiconFile(from sourceURL: URL) throws -> EnglishDomainPackInfo {
        let content = try readTextFile(at: sourceURL)
        let parsed = EnglishLexiconFileParser.parse(content: content)
        guard !parsed.isEmpty else {
            throw NSError(
                domain: "VolleyEnglishLexicon",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "未解析到有效英文/代码词条（每行一个词条，支持 # 注释）"]
            )
        }

        let dir = Self.customLexiconsDirectoryURL
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let baseName = sourceURL.deletingPathExtension().lastPathComponent
        let sanitizedBase = baseName.replacingOccurrences(of: "/", with: "_")
        let destFileName = "\(sanitizedBase).txt"
        let destURL = dir.appendingPathComponent(destFileName)
        let serialized = parsed.joined(separator: "\n") + "\n"
        try serialized.write(to: destURL, atomically: true, encoding: .utf8)

        let packID = "custom_en:\(destFileName)"
        entriesByPackID[packID] = parsed

        let info = EnglishDomainPackInfo(
            id: packID,
            name: sanitizedBase,
            icon: "doc.text",
            summary: "本地导入英文词库（\(destFileName)）",
            sampleWords: Array(parsed.prefix(5)),
            entryCount: parsed.count,
            isBuiltIn: false,
            fileName: destFileName
        )

        if let idx = customPacks.firstIndex(where: { $0.id == packID }) {
            customPacks[idx] = info
        } else {
            customPacks.append(info)
            customPacks.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }

        enabledPackIDs.insert(packID)
        persistEnabledIDs()
        rebuildPredictorDomainTerms()
        lastStatusMessage = "已导入「\(sanitizedBase)」（\(parsed.count) 条英文词条）并自动启用"
        Self.logger.info("Imported custom English lexicon \(destFileName, privacy: .public) with \(parsed.count) entries")
        return info
    }

    func deleteCustomPack(id packID: String) {
        guard let idx = customPacks.firstIndex(where: { $0.id == packID }) else { return }
        let pack = customPacks[idx]
        if let fileName = pack.fileName {
            let fileURL = Self.customLexiconsDirectoryURL.appendingPathComponent(fileName)
            try? FileManager.default.removeItem(at: fileURL)
        }
        customPacks.remove(at: idx)
        entriesByPackID.removeValue(forKey: packID)
        enabledPackIDs.remove(packID)
        persistEnabledIDs()
        rebuildPredictorDomainTerms()
        lastStatusMessage = "已移除自定义英文词库「\(pack.name)」"
    }

    // MARK: - Internal Loading & Sync

    private func loadBuiltInPacks() {
        var packs: [EnglishDomainPackInfo] = []
        for spec in Self.builtInSpecs {
            var seen = Set<String>()
            var uniqueTerms: [String] = []
            uniqueTerms.reserveCapacity(spec.terms.count)
            for t in spec.terms {
                let key = t.lowercased()
                if seen.insert(key).inserted {
                    uniqueTerms.append(t)
                }
            }
            entriesByPackID[spec.id] = uniqueTerms
            packs.append(
                EnglishDomainPackInfo(
                    id: spec.id,
                    name: spec.name,
                    icon: spec.icon,
                    summary: spec.summary,
                    sampleWords: Array(uniqueTerms.prefix(5)),
                    entryCount: uniqueTerms.count,
                    isBuiltIn: true,
                    fileName: nil
                )
            )
        }
        builtInPacks = packs
    }

    private func loadCustomPacksFromDisk() {
        let dir = Self.customLexiconsDirectoryURL
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        var loaded: [EnglishDomainPackInfo] = []
        for fileURL in files where ["txt", "tsv", "csv"].contains(fileURL.pathExtension.lowercased()) {
            guard let content = try? readTextFile(at: fileURL) else { continue }
            let parsed = EnglishLexiconFileParser.parse(content: content)
            guard !parsed.isEmpty else { continue }
            let fileName = fileURL.lastPathComponent
            let baseName = fileURL.deletingPathExtension().lastPathComponent
            let packID = "custom_en:\(fileName)"
            entriesByPackID[packID] = parsed
            loaded.append(
                EnglishDomainPackInfo(
                    id: packID,
                    name: baseName,
                    icon: "doc.text",
                    summary: "本地导入英文词库（\(fileName)）",
                    sampleWords: Array(parsed.prefix(5)),
                    entryCount: parsed.count,
                    isBuiltIn: false,
                    fileName: fileName
                )
            )
        }
        customPacks = loaded.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func persistEnabledIDs() {
        defaults.set(Array(enabledPackIDs).sorted(), forKey: Self.enabledKey)
    }

    private func rebuildPredictorDomainTerms() {
        var combined: [String] = []
        var seen = Set<String>()

        let orderedPacks = builtInPacks + customPacks
        for pack in orderedPacks where enabledPackIDs.contains(pack.id) {
            guard let terms = entriesByPackID[pack.id] else { continue }
            for term in terms {
                let key = term.lowercased()
                if seen.insert(key).inserted {
                    combined.append(term)
                }
            }
        }

        activeTermCount = combined.count
        attachedPredictor?.replaceDomainTerms(combined)
    }

    private func readTextFile(at url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8
        }
        let gbkEncoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        if let gbk = String(data: data, encoding: gbkEncoding) {
            return gbk
        }
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: - 10 Built-In Developer & Technical English Lexicon Packs

    static let builtInSpecs: [BuiltInPackSpec] = [
        BuiltInPackSpec(
            id: "en_sql",
            name: "SQL 语句",
            icon: "cylinder.split.1x2",
            summary: "SQL 常用关键字、查询子句、DDL/DML、索引与聚合函数",
            terms: [
                "SELECT * FROM", "SELECT DISTINCT", "SELECT COUNT(*)", "SELECT",
                "INSERT INTO", "VALUES", "UPDATE", "DELETE FROM",
                "CREATE TABLE", "CREATE TABLE IF NOT EXISTS", "CREATE INDEX", "CREATE UNIQUE INDEX",
                "CREATE DATABASE", "CREATE VIEW", "ALTER TABLE", "ADD COLUMN", "DROP COLUMN",
                "DROP TABLE", "DROP TABLE IF EXISTS", "DROP INDEX", "TRUNCATE TABLE",
                "WHERE", "GROUP BY", "ORDER BY", "ORDER BY DESC", "HAVING", "LIMIT", "OFFSET",
                "INNER JOIN", "LEFT JOIN", "RIGHT JOIN", "FULL OUTER JOIN", "CROSS JOIN",
                "UNION", "UNION ALL", "DISTINCT", "BETWEEN", "EXISTS", "NOT EXISTS", "IS NULL", "IS NOT NULL",
                "PRIMARY KEY", "FOREIGN KEY", "REFERENCES", "NOT NULL", "DEFAULT", "UNIQUE",
                "AUTO_INCREMENT", "GENERATED ALWAYS AS", "ON DELETE CASCADE", "ON UPDATE CASCADE",
                "ON DUPLICATE KEY UPDATE", "ON CONFLICT DO NOTHING", "ON CONFLICT DO UPDATE",
                "RETURNING", "EXPLAIN", "EXPLAIN ANALYZE", "DESCRIBE", "SHOW TABLES", "SHOW DATABASES",
                "SHOW CREATE TABLE", "SHOW PROCESSLIST", "BEGIN TRANSACTION", "START TRANSACTION",
                "COMMIT", "ROLLBACK", "SAVEPOINT", "GRANT", "REVOKE",
                "VARCHAR", "NVARCHAR", "CHAR", "TEXT", "MEDIUMTEXT", "LONGTEXT",
                "INTEGER", "BIGINT", "SMALLINT", "TINYINT", "DECIMAL", "NUMERIC", "FLOAT", "DOUBLE",
                "BOOLEAN", "DATE", "DATETIME", "TIMESTAMP", "TIMESTAMPTZ", "JSON", "JSONB", "UUID", "BLOB",
                "CURRENT_TIMESTAMP", "CURRENT_DATE", "NOW()", "COALESCE", "NULLIF", "IFNULL",
                "CASE WHEN", "THEN", "ELSE", "END", "CAST", "CONVERT", "CONCAT", "SUBSTRING",
                "COUNT(*)", "SUM", "AVG", "MIN", "MAX", "ROW_NUMBER()", "RANK()", "DENSE_RANK()",
                "OVER (PARTITION BY", "WITH RECURSIVE", "MATERIALIZED VIEW", "VACUUM ANALYZE"
            ]
        ),
        BuiltInPackSpec(
            id: "en_linux",
            name: "Linux 命令",
            icon: "terminal",
            summary: "常用 Shell 命令、系统运维、网络诊断、文本处理与权限工具",
            terms: [
                "systemctl", "systemctl status", "systemctl restart", "systemctl start", "systemctl stop",
                "systemctl enable", "systemctl reload", "systemctl daemon-reload",
                "journalctl", "journalctl -xe", "journalctl -u", "journalctl -f",
                "grep -rn", "grep -i", "grep -E", "egrep", "fgrep", "ripgrep",
                "find . -name", "find / -type f", "locate", "which", "whereis",
                "tar -zxvf", "tar -zcvf", "tar -xvf", "unzip", "gzip", "gunzip", "zcat",
                "chmod", "chmod +x", "chmod 755", "chmod 644", "chown", "chown -R",
                "mkdir -p", "rm -rf", "cp -r", "rsync -avz", "ln -s", "touch", "stat",
                "ps aux", "ps aux | grep", "top", "htop", "btop", "pgrep", "pkill", "kill -9", "killall",
                "lsof -i", "netstat -tulnp", "ss -tulnp", "ifconfig", "ip addr", "ip route",
                "iptables", "iptables -L -n", "ufw status", "firewall-cmd",
                "curl -X GET", "curl -X POST", "curl -I", "curl -sL", "wget",
                "ssh-keygen", "ssh-copy-id", "scp -r", "sftp", "telnet", "nc -zv",
                "ping", "traceroute", "mtr", "dig", "nslookup", "whois", "tcpdump", "nmap",
                "df -h", "du -sh", "du -sh *", "free -h", "lsblk", "fdisk", "mount", "umount",
                "uptime", "uname -a", "whoami", "hostname", "hostnamectl", "timedatectl", "dmesg",
                "tail -f", "tail -n", "head -n", "less", "more", "cat", "tac", "wc -l",
                "awk", "sed -i", "cut", "sort -u", "uniq -c", "tr", "xargs", "tee", "diff -u",
                "crontab -e", "crontab -l", "nohup", "screen", "tmux", "tmux attach",
                "useradd", "usermod", "passwd", "sudo", "visudo", "su -", "env", "export", "source",
                "apt update", "apt install", "yum install", "dnf install", "brew install", "brew upgrade",
                "nginx -t", "nginx -s reload", "certbot", "openssl", "base64", "sha256sum", "md5sum"
            ]
        ),
        BuiltInPackSpec(
            id: "en_devops",
            name: "Git / Docker / K8s",
            icon: "shippingbox",
            summary: "Git 版本控制、Docker 容器编排、Kubernetes 与 CI/CD 常用命令",
            terms: [
                "git status", "git add -A", "git commit -m", "git commit --amend",
                "git push origin", "git pull --rebase", "git fetch --all",
                "git checkout -b", "git switch", "git branch -a", "git merge", "git rebase",
                "git stash", "git stash pop", "git log --oneline", "git diff", "git reset --hard",
                "git cherry-pick", "git revert", "git tag", "git remote -v", "git clone", "git submodule",
                "docker ps", "docker ps -a", "docker images", "docker build -t", "docker run -it",
                "docker exec -it", "docker logs -f", "docker stop", "docker rm", "docker rmi",
                "docker compose up -d", "docker compose down", "docker compose logs -f",
                "docker compose build", "docker network ls", "docker volume ls", "docker system prune",
                "Dockerfile", "docker-compose.yml",
                "kubectl get pods", "kubectl get nodes", "kubectl get svc", "kubectl get deploy",
                "kubectl get all -A", "kubectl describe pod", "kubectl logs -f", "kubectl exec -it",
                "kubectl apply -f", "kubectl delete -f", "kubectl rollout restart", "kubectl port-forward",
                "kubectl config get-contexts", "kubectl config use-context", "kubectl top pods",
                "helm install", "helm upgrade", "helm list", "helm repo update",
                "terraform init", "terraform plan", "terraform apply", "terraform destroy",
                "ansible-playbook", "prometheus", "grafana", "elasticsearch", "logstash", "kibana",
                "kubernetes", "minikube", "kind", "istio", "envoy", "traefik", "redis-cli", "kafka"
            ]
        ),
        BuiltInPackSpec(
            id: "en_java",
            name: "Java",
            icon: "cup.and.saucer",
            summary: "Java 语言关键字、集合并发类、异常处理、Stream 与 Spring 常用注解",
            terms: [
                "public", "private", "protected", "static", "final", "abstract", "synchronized",
                "volatile", "transient", "native", "strictfp", "extends", "implements", "interface",
                "class", "enum", "record", "sealed", "permits", "package", "import",
                "instanceof", "throws", "throw", "try", "catch", "finally", "return", "switch", "default",
                "boolean", "byte", "short", "char", "long", "float", "double", "void",
                "System.out.println", "System.err.println", "System.currentTimeMillis()",
                "StringBuilder", "StringBuffer", "String", "Object", "Integer", "Long", "Double", "BigDecimal",
                "List", "ArrayList", "LinkedList", "Set", "HashSet", "TreeSet", "LinkedHashSet",
                "Map", "HashMap", "TreeMap", "LinkedHashMap", "ConcurrentHashMap",
                "Queue", "Deque", "ArrayDeque", "PriorityQueue", "Collections", "Arrays", "Objects",
                "Optional", "Optional.ofNullable", "Stream", "Collectors.toList()", "Collectors.toMap",
                "Runnable", "Callable", "Future", "CompletableFuture", "ExecutorService", "Executors",
                "ThreadPoolExecutor", "ReentrantLock", "CountDownLatch", "Semaphore", "AtomicInteger", "AtomicLong",
                "Serializable", "Comparable", "Comparator", "Iterable", "Iterator", "AutoCloseable",
                "Exception", "RuntimeException", "IOException", "NullPointerException",
                "IllegalArgumentException", "IllegalStateException", "UnsupportedOperationException",
                "LocalDate", "LocalTime", "LocalDateTime", "Instant", "Duration", "DateTimeFormatter",
                "Override", "Deprecated", "SuppressWarnings", "FunctionalInterface",
                "SpringBootApplication", "Autowired", "RestController", "Controller", "Service",
                "Repository", "Component", "Configuration", "Bean", "RequestMapping", "GetMapping",
                "PostMapping", "PutMapping", "DeleteMapping", "PathVariable", "RequestParam", "RequestBody",
                "Transactional", "Slf4j", "Builder", "Data", "Getter", "Setter", "NoArgsConstructor", "AllArgsConstructor",
                "mvn clean package", "mvn spring-boot:run", "gradle build", "javadoc"
            ]
        ),
        BuiltInPackSpec(
            id: "en_python",
            name: "Python",
            icon: "chevron.left.forwardslash.chevron.right",
            summary: "Python 关键字、内置函数、异步编程、类型标注与常用数据/Web 库",
            terms: [
                "def", "async def", "await", "class", "lambda", "return", "yield", "yield from",
                "import", "from", "elif", "else", "except", "finally", "raise", "assert",
                "with", "pass", "break", "continue", "global", "nonlocal", "True", "False", "None",
                "__init__", "__name__", "__main__", "__str__", "__repr__", "__len__", "__getitem__",
                "__enter__", "__exit__", "__call__", "__dict__", "__slots__", "__future__",
                "print", "isinstance", "issubclass", "hasattr", "getattr", "setattr", "delattr",
                "enumerate", "zip", "range", "sorted", "reversed", "filter", "reduce",
                "classmethod", "staticmethod", "property", "dataclass", "dataclasses",
                "super()", "type", "callable", "iter", "next", "input", "open", "format",
                "list", "dict", "tuple", "frozenset", "bytearray", "memoryview",
                "defaultdict", "OrderedDict", "Counter", "namedtuple", "deque", "lru_cache", "partial",
                "asyncio", "asyncio.run", "asyncio.gather", "aiohttp", "httpx", "requests",
                "typing", "Optional", "Union", "Callable", "Iterable", "Iterator", "Sequence",
                "Mapping", "Any", "Literal", "TypedDict", "Protocol", "TypeVar", "Generic",
                "pathlib", "Path", "os.path", "sys.argv", "subprocess.run", "json.loads", "json.dumps",
                "logging", "logging.getLogger", "datetime", "timedelta", "timezone", "argparse",
                "traceback", "unittest", "pytest", "pydantic", "BaseModel", "fastapi", "FastAPI",
                "uvicorn", "django", "flask", "sqlalchemy", "celery", "redis",
                "numpy", "pandas", "DataFrame", "Series", "matplotlib", "seaborn", "scikit-learn",
                "torch", "transformers", "virtualenv", "requirements.txt", "pyproject.toml", "pip install"
            ]
        ),
        BuiltInPackSpec(
            id: "en_rust",
            name: "Rust",
            icon: "gearshape.2",
            summary: "Rust 关键字、所有权与智能指针、Trait、常用宏与 Cargo 命令",
            terms: [
                "pub fn", "pub struct", "pub enum", "pub trait", "pub mod", "pub use",
                "async fn", "await", "impl", "trait", "struct", "enum", "match", "where",
                "unsafe", "extern", "crate", "super", "self", "Self", "mut", "const", "static",
                "ref", "move", "loop", "while", "break", "continue", "return", "type", "dyn",
                "Result", "Option", "Some", "None", "Vec", "VecDeque", "HashMap", "HashSet",
                "BTreeMap", "BTreeSet", "String", "Box", "Rc", "Arc", "Weak", "Cell", "RefCell",
                "Mutex", "RwLock", "OnceLock", "LazyLock", "Pin", "PhantomData", "Cow",
                "Future", "Stream", "Iterator", "IntoIterator", "ExactSizeIterator",
                "Clone", "Copy", "Debug", "Display", "Default", "PartialEq", "Eq", "PartialOrd", "Ord", "Hash",
                "From", "Into", "TryFrom", "TryInto", "AsRef", "AsMut", "Deref", "DerefMut", "Drop",
                "Send", "Sync", "Unpin", "Sized", "FnOnce", "FnMut", "Error",
                "println!", "eprintln!", "print!", "format!", "vec!", "panic!", "unreachable!",
                "todo!", "unimplemented!", "assert!", "assert_eq!", "assert_ne!", "dbg!", "matches!", "include_str!",
                "derive", "Serialize", "Deserialize", "unwrap", "unwrap_or", "unwrap_or_else",
                "unwrap_or_default", "expect", "ok_or", "ok_or_else", "map_err", "and_then",
                "iter()", "into_iter()", "iter_mut()", "collect()", "cloned()", "copied()", "to_string()", "to_owned()",
                "usize", "isize", "u8", "u16", "u32", "u64", "u128", "i8", "i16", "i32", "i64", "i128", "f32", "f64",
                "tokio", "tokio::spawn", "serde", "serde_json", "anyhow", "thiserror", "clap", "tracing", "axum",
                "cargo build", "cargo run", "cargo test", "cargo check", "cargo clippy", "cargo fmt", "cargo add"
            ]
        ),
        BuiltInPackSpec(
            id: "en_go",
            name: "Go",
            icon: "bolt.horizontal",
            summary: "Go 关键字、并发原语、标准库常用包与 Go 工具链命令",
            terms: [
                "func", "package", "import", "interface", "struct", "defer", "chan", "select",
                "range", "fallthrough", "switch", "default", "return", "type", "const", "var",
                "make", "append", "delete", "copy", "close", "panic", "recover", "uintptr", "error", "rune", "byte",
                "int8", "int16", "int32", "int64", "uint8", "uint16", "uint32", "uint64", "float32", "float64",
                "fmt.Println", "fmt.Printf", "fmt.Sprintf", "fmt.Errorf",
                "errors.New", "errors.Is", "errors.As", "errors.Join",
                "context.Context", "context.Background()", "context.TODO()", "context.WithCancel", "context.WithTimeout",
                "sync.Mutex", "sync.RWMutex", "sync.WaitGroup", "sync.Once", "sync.Map", "sync.Pool",
                "http.Handler", "http.HandlerFunc", "http.ResponseWriter", "http.Request", "http.ListenAndServe",
                "json.Marshal", "json.Unmarshal", "json.NewDecoder", "json.NewEncoder",
                "strings.Split", "strings.Join", "strings.TrimSpace", "strings.Contains", "strings.HasPrefix",
                "strconv.Atoi", "strconv.Itoa", "strconv.ParseInt", "time.Duration", "time.Now()", "time.Sleep",
                "os.Open", "os.ReadFile", "os.WriteFile", "os.Getenv", "io.Reader", "io.Writer", "io.ReadAll",
                "bytes.Buffer", "filepath.Join", "slog.Info", "slog.Error", "goroutine", "gin.Context", "gorm",
                "go build", "go run", "go test ./...", "go mod init", "go mod tidy", "go fmt ./...", "go vet ./..."
            ]
        ),
        BuiltInPackSpec(
            id: "en_swift",
            name: "Swift",
            icon: "swift",
            summary: "Swift 关键字、并发模型、SwiftUI 属性包装器与 macOS/iOS 常用框架 API",
            terms: [
                "struct", "class", "protocol", "extension", "enum", "actor", "guard", "defer",
                "async", "await", "throws", "rethrows", "try?", "try!", "catch", "switch", "where",
                "private", "fileprivate", "internal", "public", "open", "static", "final", "override",
                "mutating", "nonmutating", "lazy", "weak", "unowned", "inout", "nonisolated", "convenience",
                "typealias", "associatedtype", "some", "any", "init", "deinit", "subscript", "willSet", "didSet",
                "Sendable", "MainActor", "Observable", "ObservableObject", "Published", "State", "StateObject",
                "ObservedObject", "Environment", "EnvironmentObject", "Binding", "FocusState", "ViewBuilder",
                "Codable", "Encodable", "Decodable", "Equatable", "Hashable", "Comparable", "Identifiable", "CaseIterable",
                "Error", "LocalizedError", "CustomStringConvertible", "Result", "Optional", "Task", "TaskGroup",
                "AsyncStream", "AsyncSequence", "Continuation", "CheckedContinuation",
                "SwiftUI", "Combine", "AppKit", "Foundation", "CoreGraphics", "AVFoundation", "InputMethodKit",
                "DispatchQueue.main.async", "DispatchQueue.global", "FileManager.default", "UserDefaults.standard",
                "URLSession.shared", "JSONEncoder()", "JSONDecoder()", "NotificationCenter.default", "NSWorkspace.shared",
                "NSLock", "NSObject", "NSWindow", "NSPanel", "NSEvent", "CGEvent", "NSString", "NSRange",
                "VStack", "HStack", "ZStack", "ScrollView", "NavigationStack", "ForEach", "Picker", "Toggle", "Slider",
                "xcodebuild", "swift build", "swift test", "swift package"
            ]
        ),
        BuiltInPackSpec(
            id: "en_js_ts",
            name: "JavaScript / TypeScript",
            icon: "curlybraces",
            summary: "JS/TS 关键字、工具类型、前端 DOM/Node API、React Hooks 与包管理命令",
            terms: [
                "const", "function", "return", "async", "await", "export", "export default", "import", "import type",
                "interface", "type", "namespace", "implements", "extends", "readonly", "abstract", "override",
                "keyof", "typeof", "instanceof", "declare", "unknown", "never", "undefined", "null", "void",
                "Promise", "Promise.all", "Promise.allSettled", "Promise.race", "async/await",
                "console.log", "console.error", "console.warn", "console.table", "console.time",
                "JSON.stringify", "JSON.parse", "Object.keys", "Object.values", "Object.entries", "Object.assign",
                "Array.from", "Array.isArray", "setTimeout", "setInterval", "clearTimeout", "clearInterval",
                "fetch", "Response", "Request", "Headers", "URLSearchParams", "FormData", "AbortController",
                "document.querySelector", "document.querySelectorAll", "document.getElementById",
                "addEventListener", "removeEventListener", "localStorage", "sessionStorage", "window.location",
                "Record", "Partial", "Required", "Readonly", "Pick", "Omit", "Exclude", "Extract",
                "NonNullable", "ReturnType", "Parameters", "Awaited",
                "useState", "useEffect", "useMemo", "useCallback", "useRef", "useContext", "useReducer", "useLayoutEffect",
                "React.FC", "ReactNode", "JSX.Element", "NextResponse", "NextRequest",
                "process.env", "module.exports", "dirname", "filename", "Buffer.from",
                "npm install", "npm run dev", "npm run build", "pnpm install", "pnpm dev", "yarn build",
                "npx", "tsx", "eslint", "prettier", "vitest", "jest", "webpack", "vite", "tsconfig.json", "package.json"
            ]
        ),
        BuiltInPackSpec(
            id: "en_cpp",
            name: "C / C++",
            icon: "cpu",
            summary: "C/C++ 关键字、STL 容器、智能指针、类型转换与常用标准库函数",
            terms: [
                "include", "define", "ifdef", "ifndef", "endif", "pragma once",
                "typedef", "struct", "union", "enum class", "namespace", "using namespace",
                "template", "typename", "constexpr", "consteval", "constinit", "nullptr",
                "virtual", "override", "final", "noexcept", "explicit", "mutable", "volatile",
                "decltype", "sizeof", "alignof", "static_assert", "inline", "extern", "friend",
                "static_cast", "dynamic_cast", "reinterpret_cast", "const_cast",
                "std::vector", "std::string", "std::string_view", "std::array", "std::deque", "std::list",
                "std::map", "std::unordered_map", "std::set", "std::unordered_set", "std::pair", "std::tuple",
                "std::optional", "std::variant", "std::any", "std::span", "std::function",
                "std::shared_ptr", "std::unique_ptr", "std::weak_ptr", "std::make_shared", "std::make_unique",
                "std::cout", "std::cerr", "std::cin", "std::endl", "std::move", "std::forward",
                "std::sort", "std::find", "std::transform", "std::for_each", "std::accumulate",
                "std::thread", "std::mutex", "std::lock_guard", "std::unique_lock", "std::condition_variable",
                "std::atomic", "std::future", "std::async", "std::chrono", "std::filesystem",
                "printf", "fprintf", "snprintf", "scanf", "malloc", "calloc", "realloc", "free",
                "memcpy", "memmove", "memset", "strlen", "strcmp", "strncmp", "strcpy", "strncpy",
                "pthread_create", "pthread_join", "pthread_mutex_lock", "pthread_mutex_unlock",
                "size_t", "ssize_t", "ptrdiff_t", "int8_t", "int16_t", "int32_t", "int64_t",
                "uint8_t", "uint16_t", "uint32_t", "uint64_t", "uintptr_t",
                "cmake", "CMakeLists.txt", "Makefile", "clang++", "g++", "gdb", "lldb", "valgrind"
            ]
        )
    ]
}
