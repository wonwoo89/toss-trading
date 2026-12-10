import Foundation

/// 레포 루트의 `.env`(Node 서버와 동일한 파일)를 읽어 토스 자격증명을 얻는다.
/// 탐색 순서: $TOSS_ENV_FILE → 현재 디렉터리부터 상위로 → 실행 파일 위치부터 상위로.
struct Credentials {
    let clientId: String
    let clientSecret: String
    /// 비어 있으면(.env 에 값 없음) 첫 계좌를 /accounts 로 조회해 사용.
    let accountSeq: String?
}

enum EnvError: LocalizedError {
    case notFound
    case missing(String)

    var errorDescription: String? {
        switch self {
        case .notFound: return ".env 파일을 찾지 못했습니다. TOSS_ENV_FILE 환경변수, 레포 루트의 .env, 또는 ~/.config/toss-portfolio/.env 중 하나가 필요합니다."
        case .missing(let key): return ".env 에 \(key) 값이 없습니다."
        }
    }
}

enum Env {
    static func load() throws -> Credentials {
        guard let url = locate() else { throw EnvError.notFound }
        let values = parse(try String(contentsOf: url, encoding: .utf8))
        func need(_ key: String) throws -> String {
            guard let v = values[key], !v.isEmpty else { throw EnvError.missing(key) }
            return v
        }
        return Credentials(
            clientId: try need("TOSS_CLIENT_ID"),
            clientSecret: try need("TOSS_CLIENT_SECRET"),
            accountSeq: values["TOSS_ACCOUNT_SEQ"].flatMap { $0.isEmpty ? nil : $0 }
        )
    }

    private static func locate() -> URL? {
        let fm = FileManager.default
        if let p = ProcessInfo.processInfo.environment["TOSS_ENV_FILE"], fm.fileExists(atPath: p) {
            return URL(fileURLWithPath: p)
        }
        // 앱 번들로 실행될 때: 빌드 스크립트가 Info.plist 에 박아 둔 .env 경로.
        if let p = Bundle.main.object(forInfoDictionaryKey: "TossEnvFile") as? String, fm.fileExists(atPath: p) {
            return URL(fileURLWithPath: p)
        }
        let fallback = fm.homeDirectoryForCurrentUser.appendingPathComponent(".config/toss-portfolio/.env")
        if fm.fileExists(atPath: fallback.path) { return fallback }
        let starts = [
            URL(fileURLWithPath: fm.currentDirectoryPath),
            URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent(),
        ]
        for start in starts {
            var dir = start.standardizedFileURL
            for _ in 0..<12 {
                let candidate = dir.appendingPathComponent(".env")
                if fm.fileExists(atPath: candidate.path) { return candidate }
                let parent = dir.deletingLastPathComponent()
                if parent == dir { break }
                dir = parent
            }
        }
        return nil
    }

    private static func parse(_ text: String) -> [String: String] {
        var out: [String: String] = [:]
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces)
            var value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if value.count >= 2, let f = value.first, let l = value.last, f == l, f == "\"" || f == "'" {
                value = String(value.dropFirst().dropLast())
            }
            out[key] = value
        }
        return out
    }
}
