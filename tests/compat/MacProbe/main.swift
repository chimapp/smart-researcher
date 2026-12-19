// Local MCP compatibility probe. The only documents are three invented PDFs.
// No file arguments, user library, network access or persistent content.
import Foundation
import PDFKit
import CoreText
import CoreGraphics

typealias Object = [String:Any]
struct Failure: Error {
    let message: String
    init(_ text: String) { message = text }
}

struct Paper {
    let id: String
    let title: String
    let folder: String
    let pages: [String]

    init(_ id: String, _ title: String, _ folder: String, _ passage: String) throws {
        self.id = id
        self.title = title
        self.folder = folder
        let contents = [
            "Fictional study. \(title). For connection testing only.",
            passage
        ]
        let buffer = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 640, height: 360)
        guard let sink = CGDataConsumer(data: buffer as CFMutableData),
              let ctx = CGContext(consumer: sink, mediaBox: &box, nil) else {
            throw Failure("PDF generation failed")
        }
        for line in contents {
            ctx.beginPDFPage(nil)
            ctx.textPosition = CGPoint(x: 20, y: 300)
            let text = NSAttributedString(string: line, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String):
                    CTFontCreateWithName("Helvetica" as CFString, 12, nil)
            ])
            CTLineDraw(CTLineCreateWithAttributedString(text), ctx)
            ctx.endPDFPage()
        }
        ctx.closePDF()
        guard let pdf = PDFDocument(data: buffer as Data), pdf.pageCount == contents.count else {
            throw Failure("PDF creation failed")
        }
        pages = (0..<pdf.pageCount).map {
            pdf.page(at: $0)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
        guard pages == contents else { throw Failure("PDFKit text extraction mismatch") }
    }
}

let papers: [Paper]
do {
    papers = try [
        Paper("reed", "The Daily Table", "Literary studies",
              "In Psalm 23, the shepherd is a picture of daily provision for the flock."),
        Paper("ash", "The Royal Staff", "Commentaries",
              "In Psalm 23, the shepherd is a royal title rather than a picture of daily care."),
        Paper("fern", "The Waiting Field", "Land studies",
              "The fallow field gives the soil time to recover.")
    ]
} catch {
    FileHandle.standardError.write(Data("Could not prepare synthetic PDFs.\n".utf8))
    exit(1)
}

let words: (String) -> [String] = { $0.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init) }
let string: Object = ["type":"string", "minLength":1, "maxLength":160]
let source: Object = ["type":"string", "enum":papers.map(\.id)]
func tool(_ name: String, _ description: String, _ properties: Object) -> Object {
    ["name":name, "description":description,
     "inputSchema":["type":"object", "properties":properties, "additionalProperties":false,
                    "required":properties.keys.sorted()] as Object,
     "annotations":["readOnlyHint":true, "destructiveHint":false, "openWorldHint":false]]
}
let tools = [
    tool("search_library", "Search the fictional Smart Researcher PDF collection by keywords. Use short words like shepherd. Returns PDF pages and source IDs.", ["query":string]),
    tool("read_passage", "Read an exact PDF page and its fresh lookup receipt. Cite title and PDF page. The receipt is separate from the quotation.", ["source_id":source, "page":["type":"integer", "minimum":1, "maximum":2] as Object]),
    tool("verify_quote", "Check an exact, case-sensitive quotation within one fictional PDF. A match only confirms text.", ["source_id":source, "text":string])
]

func encode(_ value: Any) throws -> String {
    let data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
    return String(decoding:data, as: UTF8.self)
}

func location(_ doc: Paper, _ index: Int) -> Object {
    ["source_id":doc.id, "title":doc.title, "folder":doc.folder, "pdf_page":index+1,
     "text":doc.pages[index], "synthetic":true]
}

func call(_ name: String, _ args: Object) throws -> Object {
    guard let schema = tools.first(where: { $0["name"] as? String == name })?["inputSchema"] as? Object,
          let required = schema["required"] as? [String], Set(required) == Set(args.keys) else {
        throw Failure("Unknown tool or invalid argument names")
    }
    func input(_ key: String) throws -> String {
        guard let value = args[key] as? String, !value.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
              value.count <= 160 else { throw Failure("Expected 1 to 160 characters") }
        return value
    }
    if name == "search_library" {
        let terms = Set(words(try input("query")))
        guard !terms.isEmpty else { throw Failure("Supply a keyword") }
        var matches = [Object]()
        for paper in papers {
            for i in paper.pages.indices {
                if terms.isSubset(of: Set(words(paper.pages[i] + " " + paper.folder))) {
                    matches.append(location(paper,i))
                }
            }
        }
        return ["matches":matches, "documents_searched":papers.count, "synthetic":true]
    }
    guard let paper = papers.first(where: { $0.id == args["source_id"] as? String }) else {
        throw Failure("Unknown synthetic source ID")
    }
    if name == "read_passage" {
        guard let n = args["page"] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
              let page = Int(exactly:n), (1...paper.pages.count).contains(page) else {
            throw Failure("Unknown PDF page")
        }
        var result = location(paper, page-1)
        // Generated per call so a repeated answer from chat history cannot pass.
        result["receipt"] = "SR-" + UUID().uuidString.prefix(8)
        return result
    }
    let quote = try input("text")
    let hits = paper.pages.indices.filter { paper.pages[$0].contains(quote) }
    return ["synthetic":true, "source_id":paper.id, "exact_match":!hits.isEmpty, "pdf_pages":hits.map { $0+1 }]
}

func handle(_ request: Object) -> Object? {
    guard let id = request["id"] else { return nil } // Notifications have no reply.
    func error(_ code: Int, _ message: String) -> Object {
        ["jsonrpc":"2.0","id":id,"error":["code":code,"message":message] as Object]
    }
    guard request["jsonrpc"] as? String == "2.0", let method = request["method"] as? String else {
        return error(-32600,"Invalid request")
    }
    let params = request["params"] as? Object ?? [:]
    let result: Object
    switch method {
    case "initialize":
        let offered = params["protocolVersion"] as? String ?? ""
        let supported = ["2025-11-25","2025-06-18","2025-03-26","2024-11-05"]
        result = ["protocolVersion":supported.contains(offered) ? offered : supported[0],
                  "capabilities":["tools":["listChanged":false]],
                  "serverInfo":["name":"smart-researcher-probe","version":"0.1.0"],
                  "instructions":"Only fictional test PDFs. Never report these as academic evidence. Use read_passage for a fresh receipt on each lookup."]
    case "ping": result = [:]
    case "tools/list": result = ["tools":tools]
    case "tools/call":
        guard let name = params["name"] as? String, let args = params["arguments"] as? Object else {
            return error(-32602,"Expected name and arguments")
        }
        do {
            let payload = try call(name,args)
            result = ["content":[["type":"text","text":try encode(payload)]],"isError":false]
        } catch {
            result = ["content":[["type":"text","text":(error as? Failure)?.message ?? "Tool failure"]],"isError":true]
        }
    default: return error(-32601,"Method not found")
    }
    return ["jsonrpc":"2.0","id":id,"result":result]
}

while let line = readLine() {
    autoreleasepool {
        let response: Object
        if let obj = try? JSONSerialization.jsonObject(with:Data(line.utf8)) as? Object {
            guard let reply = handle(obj) else { return }
            response = reply
        } else {
            response = ["jsonrpc":"2.0","id":NSNull(),"error":["code":-32700,"message":"Parse error"] as Object]
        }
        if let encoded = try? encode(response) { FileHandle.standardOutput.write(Data((encoded+"\n").utf8)) }
    }
}
