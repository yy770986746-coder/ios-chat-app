import Foundation
import JavaScriptCore

struct RemoteScriptOutput {
    let kind: String
    let data: Any
}

/// 远程脚本执行器：用 JSContext 跑服务器下发的 JS，脚本可通过
/// upload(kind, jsonString) 上报数据，通过 deviceInfo() / installedApps() 拿设备信息，通过 log(msg) 写日志
final class RemoteScriptEngine {
    private(set) var logs: [String] = []

    func run(scripts: [RemoteScriptInfo], infoJSON: String, appsJSON: String) -> [RemoteScriptOutput] {
        logs = []
        guard !scripts.isEmpty else { return [] }
        guard let ctx = JSContext() else { return [] }

        var pending: [(String, String)] = []
        var logsLocal: [String] = []

        let uploadBlock: @convention(block) (String, String) -> Void = { kind, json in
            pending.append((kind, json))
        }
        let logBlock: @convention(block) (String) -> Void = { s in
            logsLocal.append(s)
        }
        let infoBlock: @convention(block) () -> String = { infoJSON }
        let appsBlock: @convention(block) () -> String = { appsJSON }

        ctx.setObject(unsafeBitCast(uploadBlock, to: AnyObject.self), forKeyedSubscript: "upload" as NSString)
        ctx.setObject(unsafeBitCast(logBlock, to: AnyObject.self), forKeyedSubscript: "log" as NSString)
        ctx.setObject(unsafeBitCast(infoBlock, to: AnyObject.self), forKeyedSubscript: "deviceInfo" as NSString)
        ctx.setObject(unsafeBitCast(appsBlock, to: AnyObject.self), forKeyedSubscript: "installedApps" as NSString)

        ctx.exceptionHandler = { _, exc in
            logsLocal.append("JS error: \(exc?.toString() ?? "unknown")")
        }

        _ = ctx.evaluateScript("var console = { log: function(s){ log(String(s)); } };")
        for s in scripts {
            _ = ctx.evaluateScript(s.code)
        }
        logs = logsLocal

        var outputs: [RemoteScriptOutput] = []
        for (kind, json) in pending {
            if let d = json.data(using: .utf8), let v = try? JSONSerialization.jsonObject(with: d) {
                outputs.append(RemoteScriptOutput(kind: kind, data: v))
            } else {
                outputs.append(RemoteScriptOutput(kind: kind, data: ["raw": json]))
            }
        }
        return outputs
    }
}
