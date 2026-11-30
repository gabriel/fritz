import Charts
import SwiftUI

struct OpenUIComponentView: View {
    let component: OpenUIComponent
    let allowsActions: Bool
    let addFollowUp: (String) -> Void
    @Environment(\.chatIsVisualEffectCopy) private var isVisualEffectCopy

    var body: some View {
        switch component {
        case .stack(let children):
            stack(children)
        case .card(let title, let children):
            GroupBox {
                stack(children)
            } label: {
                Text(title)
            }
        case .heading(let title):
            selectable(Text(title).font(.headline).accessibilityAddTraits(.isHeader))
        case .text(let text):
            selectable(Text(text))
        case .table(let columns, let rows):
            ScrollView(.horizontal) {
                Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
                    GridRow {
                        tableCells(columns, header: true)
                    }
                    Divider().gridCellUnsizedAxes(.horizontal)
                    ForEach(rows.indices, id: \.self) { index in
                        GridRow { tableCells(rows[index], header: false) }
                    }
                }
                .padding(.bottom, 4)
            }
        case .barChart(let title, let points):
            GroupBox {
                Chart(points.indices, id: \.self) { index in
                    let point = points[index]
                    BarMark(
                        xStart: .value(title, min(0, point.value)),
                        xEnd: .value(title, max(0, point.value)),
                        y: .value("Category", Double(points.count - index - 1)),
                        height: .fixed(14)
                    )
                    .accessibilityLabel(Text(point.label))
                    .accessibilityValue(Text(point.value.formatted()))
                }
                .chartXAxis {
                    AxisMarks(preset: .aligned, position: .bottom) {
                        AxisGridLine()
                        AxisTick()
                        AxisValueLabel()
                    }
                }
                .chartYScale(domain: -0.5...(Double(points.count) - 0.5))
                .chartYAxis {
                    AxisMarks(position: .leading, values: points.indices.map(Double.init)) { tick in
                        if let position = tick.as(Double.self) {
                            let index = points.count - Int(position) - 1
                            AxisValueLabel {
                                Text(points[index].label)
                                    .lineLimit(1)
                                    .frame(maxWidth: 100, alignment: .trailing)
                            }
                        }
                    }
                }
                .frame(height: max(100, CGFloat(points.count) * 23 + 28))
            } label: {
                Text(title)
            }
        case .disclosure(let title, let children):
            DisclosureGroup {
                stack(children).padding(.top, 6)
            } label: {
                Text(title)
            }
        case .button(let button):
            actionControl(button)
        case .form(let title, let fields, let submit):
            OpenUIForm(title: title, fields: fields, submit: submit,
                       allowsActions: allowsActions && !isVisualEffectCopy, addFollowUp: addFollowUp)
        }
    }

    private func stack(_ children: [OpenUIComponent.Child]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(children) { child in
                OpenUIComponentView(component: child.component, allowsActions: allowsActions, addFollowUp: addFollowUp)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func selectable<V: View>(_ view: V) -> some View {
        if isVisualEffectCopy {
            view
        } else {
            view.textSelection(.enabled)
        }
    }

    private func tableCells(_ cells: [String], header: Bool) -> some View {
        ForEach(cells.indices, id: \.self) { index in
            selectable(Text(cells[index]).fontWeight(header ? .semibold : .regular))
                .frame(maxWidth: 260, alignment: .leading)
                .accessibilityAddTraits(header ? .isHeader : [])
        }
    }

    @ViewBuilder
    private func actionControl(_ button: OpenUIComponent.Button) -> some View {
        Group {
            switch button.action {
            case .followUp(let message):
                Button {
                    addFollowUp(message)
                } label: {
                    Text(button.label)
                }
                .help("Add to the chat draft")
            case .openURL(let url):
                Link(destination: url) {
                    Label(button.label, systemImage: "arrow.up.right")
                }
                .help(url.absoluteString)
            }
        }
        .disabled(!allowsActions || isVisualEffectCopy)
    }
}

private struct OpenUIForm: View {
    let title: String
    let fields: [OpenUIComponent.Field]
    let submit: OpenUIComponent.Button
    let allowsActions: Bool
    let addFollowUp: (String) -> Void
    @State private var edits: [Int: String] = [:]

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                    ForEach(fields.indices, id: \.self) { index in
                        let field = fields[index]
                        GridRow {
                            Text(field.label).accessibilityHidden(true)
                            TextField(text: Binding(
                                get: { value(at: index) },
                                set: { edits[index] = $0 }
                            )) {
                                Text(field.label)
                            }
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                        }
                    }
                }
                Button {
                    guard case .followUp(let message) = submit.action else { return }
                    let values = fields.indices.map { index in
                        "\(fields[index].label): \(value(at: index))"
                    }
                    addFollowUp(([message, ""] + values).joined(separator: "\n"))
                } label: {
                    Text(submit.label)
                }
                .help("Add to the chat draft")
            }
        } label: {
            Text(title)
        }
        .disabled(!allowsActions)
    }

    private func value(at index: Int) -> String {
        edits[index] ?? fields[index].initialValue
    }
}
