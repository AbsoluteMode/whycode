import SwiftUI

struct ProjectTabs: View {
    let projects: Projects

    var body: some View {
        ViewThatFits(in: .horizontal) {
            tabs().fixedSize()
            GeometryReader { area in
                ScrollViewReader { reader in
                    ScrollView(.horizontal) {
                        tabs(maxWidth: area.size.width)
                    }
                    .scrollIndicators(.hidden)
                    .scrollBounceBehavior(.basedOnSize)
                    .onChange(of: projects.current, initial: true) {
                        if let current = projects.current { reader.scrollTo(current) }
                    }
                    .onChange(of: area.size.width) {
                        if let current = projects.current { reader.scrollTo(current) }
                    }
                }
            }
            .frame(height: 30)
        }
    }

    private func tabs(maxWidth: CGFloat? = nil) -> some View {
        HStack(spacing: 4) {
            ForEach(projects.folders, id: \.self) { folder in
                ProjectTab(
                    title: projects.title(for: folder),
                    selected: projects.current == folder,
                    select: { projects.select(folder) },
                    close: { projects.close(folder) }
                )
                .frame(maxWidth: maxWidth)
                .help(folder.path)
                .id(folder)
            }
        }
    }
}

private struct ProjectTab: View {
    let title: String
    let selected: Bool
    let select: () -> Void
    let close: () -> Void

    @Environment(\.colorScheme) private var scheme
    private var blue: Color { scheme == .dark ? Color(red: 0.56, green: 0.72, blue: 1) : Color(red: 0.12, green: 0.32, blue: 0.72) }

    var body: some View {
        HStack(spacing: 0) {
            Button(action: select) {
                Text(title)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 148)
                    .padding(.leading, 12)
                    .padding(.trailing, 4)
                    .frame(height: 28)
                    .contentShape(Rectangle())
            }
            .controlStyle(ProjectButtonStyle(restOpacity: 0))
            .foregroundStyle(selected ? blue : Color.paper(0.27))
            .accessibilityAddTraits(selected ? .isSelected : [])
            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .medium))
                    .frame(width: 26, height: 28)
                    .contentShape(Rectangle())
            }
            .controlStyle(ProjectButtonStyle(restOpacity: 0))
            .foregroundStyle(selected ? blue : Color.paper(0.38))
            .accessibilityLabel("Close Tab \(title)")
            .help("Close Tab")
        }
        .background(selected ? blue.opacity(scheme == .dark ? 0.16 : 0.09) : Color.primary.opacity(0.035), in: .rect(cornerRadius: 7))
    }
}
