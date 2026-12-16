import SwiftUI
import AgentMasterCore

public struct TodoPanel: View {
    let todos: [TodoItem]

    public init(todos: [TodoItem]) {
        self.todos = todos
    }

    public var body: some View {
        if todos.isEmpty {
            EmptyHint("No tasks yet")
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(todos) { todo in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: todo.status == .completed ? "checkmark.circle.fill" :
                              todo.status == .inProgress ? "circle.lefthalf.filled" : "circle")
                            .foregroundStyle(todo.status == .completed ? Palette.success :
                                             todo.status == .inProgress ? Palette.teal : Palette.muted)
                            .accessibilityLabel(todo.status == .inProgress ? "In progress" : todo.status.rawValue)
                        Text(todo.subject)
                            .foregroundStyle(todo.status == .completed ? Palette.muted : Palette.text)
                            .lineLimit(2)
                    }
                    .font(.system(size: 13))
                    .padding(.horizontal, 6)
                }
            }
        }
    }
}
