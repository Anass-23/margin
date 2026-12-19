import SwiftUI

struct EditableTableCard: View {
    @Binding var table: NoteTable
    var canMoveUp: Bool = false
    var canMoveDown: Bool = false
    var onMoveUp: () -> Void = {}
    var onMoveDown: () -> Void = {}
    let onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Table title & compact controls
            HStack(spacing: 6) {
                TextField("Untitled table", text: $table.title)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.ink)

                Spacer()

                Button {
                    table.rows.append(Array(repeating: "", count: max(1, table.headers.count)))
                } label: {
                    Label("Row", systemImage: "plus")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.muted)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Theme.surface, in: Capsule())
                }
                .buttonStyle(.plain)
                .help("Add row")

                Button {
                    let next = table.headers.count + 1
                    table.headers.append("Column \(next)")
                    for i in table.rows.indices {
                        table.rows[i].append("")
                    }
                } label: {
                    Label("Col", systemImage: "plus")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.muted)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Theme.surface, in: Capsule())
                }
                .buttonStyle(.plain)
                .help("Add column")

                if canMoveUp {
                    IconToolbarButton(icon: "arrow.up", help: "Move table up", action: onMoveUp)
                }
                if canMoveDown {
                    IconToolbarButton(icon: "arrow.down", help: "Move table down", action: onMoveDown)
                }
                IconToolbarButton(icon: "trash", help: "Delete table", action: onDelete)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Theme.card)

            Rectangle().fill(Theme.border).frame(height: 1)

            // Header row
            HStack(spacing: 0) {
                ForEach(table.headers.indices, id: \.self) { col in
                    HStack(spacing: 4) {
                        TextField("Header", text: Binding(
                            get: { table.headers.indices.contains(col) ? table.headers[col] : "" },
                            set: { if table.headers.indices.contains(col) { table.headers[col] = $0 } }
                        ))
                        .textFieldStyle(.plain)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.ink)

                        if table.headers.count > 1 {
                            Button {
                                guard table.headers.indices.contains(col), table.headers.count > 1 else { return }
                                var updated = table
                                updated.headers.remove(at: col)
                                for i in updated.rows.indices where updated.rows[i].indices.contains(col) {
                                    updated.rows[i].remove(at: col)
                                }
                                table = updated
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 8.5, weight: .semibold))
                                    .foregroundStyle(Theme.subtle.opacity(0.7))
                            }
                            .buttonStyle(.plain)
                            .help("Remove column")
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .trailing) {
                        if col < table.headers.count - 1 {
                            Rectangle().fill(Theme.border).frame(width: 1)
                        }
                    }
                }
                Spacer().frame(width: 28)
            }
            .background(Theme.surface.opacity(0.75))

            // Data rows
            ForEach(table.rows.indices, id: \.self) { row in
                Rectangle().fill(Theme.border).frame(height: 1)
                HStack(spacing: 0) {
                    ForEach(table.headers.indices, id: \.self) { col in
                        TextField("—", text: Binding(
                            get: {
                                guard table.rows.indices.contains(row), table.rows[row].indices.contains(col) else { return "" }
                                return table.rows[row][col]
                            },
                            set: { value in
                                guard table.rows.indices.contains(row) else { return }
                                while table.rows[row].count <= col { table.rows[row].append("") }
                                table.rows[row][col] = value
                            }
                        ))
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.ink)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .overlay(alignment: .trailing) {
                            if col < table.headers.count - 1 {
                                Rectangle().fill(Theme.border).frame(width: 1)
                            }
                        }
                    }

                    Button {
                        guard table.rows.indices.contains(row), table.rows.count > 1 else { return }
                        var updated = table
                        updated.rows.remove(at: row)
                        table = updated
                    } label: {
                        Image(systemName: "minus.circle")
                            .font(.system(size: 11))
                            .foregroundStyle(table.rows.count > 1 ? Theme.subtle : .clear)
                    }
                    .buttonStyle(.plain)
                    .frame(width: 28)
                    .disabled(table.rows.count <= 1)
                    .help("Remove row")
                }
                .background(Theme.card)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 11))
        .overlay(RoundedRectangle(cornerRadius: 11).stroke(Theme.borderStrong, lineWidth: 1))
    }
}

