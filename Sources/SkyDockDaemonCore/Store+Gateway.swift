import Foundation
import SkyDockKit

/// The gateway's request log: metadata only (when, which model and provider, status, tokens,
/// cost, which providers were tried). Never a message or an answer.
extension Store {
    /// Version 5: the LLM gateway's request log.
    static let version5Schema = """
        CREATE TABLE IF NOT EXISTS gateway_requests(
            id TEXT PRIMARY KEY, started_at REAL NOT NULL, duration_ms INTEGER NOT NULL, first_byte_ms INTEGER,
            requested_model TEXT NOT NULL, provider TEXT, model TEXT, status INTEGER NOT NULL,
            stream INTEGER NOT NULL DEFAULT 0, input_tokens INTEGER NOT NULL DEFAULT 0,
            output_tokens INTEGER NOT NULL DEFAULT 0, estimated INTEGER NOT NULL DEFAULT 0, cost REAL,
            attempts_json TEXT NOT NULL DEFAULT '[]', error TEXT);
        CREATE INDEX IF NOT EXISTS gateway_requests_time ON gateway_requests(started_at DESC);
    """

    public func saveGatewayRequest(_ r: GatewayRequestRecord) throws {
        try upsert("gateway_requests", ["id", "started_at", "duration_ms", "first_byte_ms", "requested_model", "provider", "model",
                                        "status", "stream", "input_tokens", "output_tokens", "estimated", "cost", "attempts_json",
                                        "error"],
                   [.text(r.id), time(r.startedAt), .int(Int64(r.durationMs)), r.firstByteMs.map { .int(Int64($0)) } ?? .null,
                    .text(r.requestedModel), text(r.provider), text(r.model), .int(Int64(r.status)), flag(r.stream),
                    .int(Int64(r.inputTokens)), .int(Int64(r.outputTokens)), flag(r.estimated), r.cost.map { .double($0) } ?? .null,
                    jsonText(r.attempts), text(r.error)])
    }

    private func gatewayRequest(from r: SQLiteDatabase.Row) -> GatewayRequestRecord? {
        guard let id = r.string("id") else { return nil }
        return GatewayRequestRecord(
            id: id, startedAt: r.date("started_at") ?? Date(), durationMs: Int(r.int("duration_ms") ?? 0),
            firstByteMs: r.int("first_byte_ms").map { Int($0) }, requestedModel: r.string("requested_model") ?? "",
            provider: r.string("provider"), model: r.string("model"), status: Int(r.int("status") ?? 0), stream: r.bool("stream"),
            inputTokens: Int(r.int("input_tokens") ?? 0), outputTokens: Int(r.int("output_tokens") ?? 0),
            estimated: r.bool("estimated"), cost: r.double("cost"),
            attempts: decodeJSON(r.string("attempts_json"), as: [GatewayAttempt].self) ?? [], error: r.string("error"))
    }

    /// Newest first; `since` limits it to requests started at or after that time.
    public func gatewayRequests(since: Date? = nil, limit: Int = 100) throws -> [GatewayRequestRecord] {
        try db.query("SELECT * FROM gateway_requests WHERE started_at >= ? ORDER BY started_at DESC LIMIT ?",
                     [time(since ?? Date(timeIntervalSince1970: 0)), .int(Int64(max(1, limit)))]).compactMap(gatewayRequest(from:))
    }

    /// What a provider's answers cost since `since`.
    public func gatewayCost(provider: String, since: Date) throws -> Double {
        try db.query("SELECT COALESCE(SUM(cost), 0) AS total FROM gateway_requests WHERE provider = ? AND started_at >= ?",
                     [.text(provider), time(since)]).first?.double("total") ?? 0
    }

    public func pruneGatewayRequests(olderThan date: Date) throws {
        try db.run("DELETE FROM gateway_requests WHERE started_at < ?", [time(date)])
    }
}
