import Foundation

enum OpenUIResponse {
    enum Section {
        case markdown(Substring)
        case interface(source: Substring, program: OpenUIProgram, isPending: Bool)
    }

    static func sections(in response: String, isStreaming: Bool) -> [Section] {
        guard response.contains("openui-lang") else { return [.markdown(response[...])] }
        var sections: [Section] = []
        var markdownStart = response.startIndex
        var openFence: Fence?
        var lineStart = response.startIndex
        while lineStart < response.endIndex {
            let lineEnd = response[lineStart...].firstIndex(where: \.isNewline) ?? response.endIndex
            let next = lineEnd == response.endIndex ? lineEnd : response.index(after: lineEnd)
            let line = response[lineStart..<lineEnd]
            if let fence = openFence {
                if fence.closes(with: line), !isStreaming || next != lineEnd {
                    if fence.isOpenUI {
                        let source = response[fence.start..<next]
                        let program = OpenUIProgram(response[fence.bodyStart..<lineStart], streaming: false)
                        sections.append(.interface(source: source, program: program, isPending: false))
                        markdownStart = next
                    }
                    openFence = nil
                }
            } else if let fence = Fence(line, bodyStart: next) {
                openFence = fence
                if fence.isOpenUI, markdownStart < lineStart {
                    sections.append(.markdown(response[markdownStart..<lineStart]))
                    markdownStart = lineStart
                }
            }
            lineStart = next
        }

        if let fence = openFence, fence.isOpenUI {
            let program = OpenUIProgram(response[fence.bodyStart...], streaming: isStreaming)
            sections.append(.interface(source: response[fence.start...], program: program, isPending: isStreaming))
        } else if markdownStart < response.endIndex || sections.isEmpty {
            sections.append(.markdown(response[markdownStart...]))
        }
        return sections
    }

    private struct Fence {
        let start: String.Index
        let bodyStart: String.Index
        let marker: Character
        let length: Int
        let isOpenUI: Bool

        init?(_ line: Substring, bodyStart: String.Index) {
            let indent = line.prefix(while: { $0 == " " })
            let text = line.dropFirst(indent.count)
            guard indent.count <= 3, let marker = text.first, marker == "`" || marker == "~" else { return nil }
            let count = text.prefix(while: { $0 == marker }).count
            guard count >= 3 else { return nil }
            let info = text.dropFirst(count)
            guard marker != "`" || !info.contains("`") else { return nil }
            self.start = line.startIndex
            self.bodyStart = bodyStart
            self.marker = marker
            self.length = count
            self.isOpenUI = info.trimmingCharacters(in: .whitespaces) == "openui-lang"
        }

        func closes(with line: Substring) -> Bool {
            let indent = line.prefix(while: { $0 == " " }).count
            guard indent <= 3 else { return false }
            let text = line.dropFirst(indent)
            let count = text.prefix(while: { $0 == marker }).count
            return count >= length && text.dropFirst(count).allSatisfy(\.isWhitespace)
        }
    }
}
