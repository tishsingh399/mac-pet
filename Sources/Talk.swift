import SwiftUI

/// What the Talk to Bee panel shows. The controller owns the Claude calls; this is only the conversation.
final class TalkModel: ObservableObject {
    struct Message: Identifiable, Equatable {
        enum Who { case you, note, pet }
        let id = UUID()
        var who: Who
        var text: String
        var thinking = false
        var failed = false
    }
    @Published var messages: [Message] = []
    @Published var draft = ""
    @Published var filesOn = false
    @Published var folder: String?
    @Published var focusTick = 0   // bump to put the cursor back in the composer

    var busy: Bool { messages.contains { $0.thinking } }
    var canSend: Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !busy }
}

struct TalkActions {
    var send: () -> Void
    var saveNote: () -> Void
    var newChat: () -> Void
    var toggleFiles: () -> Void
    var chooseFolder: () -> Void
}

private enum Ink {
    static let accent = Color(red: 0.95, green: 0.55, blue: 0.22)   // Bee's ember orange, shared with Burn Notes
    static let you = Color(red: 0.95, green: 0.55, blue: 0.22).opacity(0.16)
    static let pet = Color.primary.opacity(0.06)
    static let failed = Color.red.opacity(0.12)
}

struct TalkView: View {
    @ObservedObject var model: TalkModel
    let name: String
    let avatar: NSImage
    let actions: TalkActions
    @FocusState private var composing: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.5)
            conversation
            composer
        }
        .frame(minWidth: 400, minHeight: 420)
        .onChange(of: model.focusTick) { composing = true }
        .onAppear { composing = true }
    }

    // MARK: header

    private var header: some View {
        HStack(spacing: 10) {
            Avatar(image: avatar, size: 34)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(.system(size: 14, weight: .semibold))
                Text(model.busy ? "thinking…" : "Remembers this chat until you start a new one")
                    .font(.system(size: 11))
                    .foregroundStyle(model.busy ? Ink.accent : .secondary)
                    .contentTransition(.opacity)
            }
            Spacer()
            Button(action: actions.newChat) { Label("New chat", systemImage: "square.and.pencil") }
                .buttonStyle(Pill())
                .disabled(model.messages.isEmpty || model.busy)
                .help("Start over. \(name) forgets this chat.")
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }

    // MARK: conversation

    private var conversation: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if model.messages.isEmpty { welcome }
                    ForEach(model.messages) { message in
                        Bubble(message: message, avatar: avatar).id(message.id)
                    }
                }
                .padding(16)
            }
            .onChange(of: model.messages) {
                guard let last = model.messages.last else { return }
                withAnimation(.easeOut(duration: 0.2)) { scroll.scrollTo(last.id, anchor: .bottom) }
            }
        }
    }

    private var welcome: some View {
        VStack(spacing: 12) {
            Avatar(image: avatar, size: 72).padding(.top, 24)
            Text("Hi, I'm \(name).").font(.system(size: 17, weight: .semibold))
            Text("Talk to me like you'd talk to Claude. Type or dictate, then press Return.\nSay \u{201C}save that as a note\u{201D} and it lands on your desktop in Burn Notes.")
                .font(.system(size: 12.5)).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 6) {
                ForEach(["What's on my Burn Notes?", "Save a note: call the vet at 5", "Help me plan the rest of my day"], id: \.self) { idea in
                    Button { model.draft = idea; model.focusTick += 1 } label: {
                        Text(idea).font(.system(size: 12.5)).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(Pill(wide: true))
                }
            }
            .frame(maxWidth: 300).padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: composer

    private var composer: some View {
        VStack(spacing: 8) {
            HStack(alignment: .bottom, spacing: 8) {
                TextField("Message \(name)…", text: $model.draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13.5))
                    .lineLimit(1...6)
                    .focused($composing)
                    .onSubmit { if model.canSend { actions.send() } }   // Return sends; ⌥Return adds a line
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .background(RoundedRectangle(cornerRadius: 18).fill(Color.primary.opacity(0.05)))
                    .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(composing ? Ink.accent.opacity(0.6) : Color.primary.opacity(0.1)))
                    .accessibilityLabel("Message")
                Button(action: actions.send) {
                    Image(systemName: "arrow.up").font(.system(size: 14, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(model.canSend ? Ink.accent : Color.secondary.opacity(0.35)))
                }
                .buttonStyle(.plain)
                .disabled(!model.canSend)
                .keyboardShortcut(.return, modifiers: .command)
                .accessibilityLabel("Send")
                .help("Send (Return)")
            }
            HStack(spacing: 8) {
                Button(action: actions.saveNote) { Label("Save as note", systemImage: "flame") }
                    .buttonStyle(Pill())
                    .disabled(model.busy)
                    .help("Saves what you typed, or the best point from the chat, as a sticky in Burn Notes")
                Button(action: actions.toggleFiles) {
                    Label(model.filesOn ? "Can change files" : "Can't change files",
                          systemImage: model.filesOn ? "folder.fill" : "folder")
                }
                .buttonStyle(Pill(on: model.filesOn))
                .help(model.filesOn ? "Click to stop \(name) changing files" : "Let \(name) change files in a folder you pick")
                if model.filesOn, let folder = model.folder {
                    Button(action: actions.chooseFolder) {
                        Text((folder as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
                    }
                    .buttonStyle(.link).font(.system(size: 11.5))
                    .help("Pick another folder")
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 14)
    }
}

private struct Avatar: View {
    let image: NSImage
    let size: CGFloat
    var body: some View {
        Image(nsImage: image).resizable().interpolation(.none).aspectRatio(contentMode: .fit)
            .padding(size * 0.1)
            .frame(width: size, height: size)
            .background(Circle().fill(Ink.accent.opacity(0.14)))
            .clipShape(Circle())
            .accessibilityHidden(true)
    }
}

private struct Bubble: View {
    let message: TalkModel.Message
    let avatar: NSImage

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            if message.who == .pet { Avatar(image: avatar, size: 26) } else { Spacer(minLength: 48) }
            VStack(alignment: message.who == .pet ? .leading : .trailing, spacing: 3) {
                if message.who == .note {
                    Label("Saving as a note", systemImage: "flame.fill").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Ink.accent)
                }
                Group {
                    if message.thinking { TypingDots() } else {
                        Text(message.text).font(.system(size: 13.5)).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 16).fill(fill))
            }
            if message.who == .pet { Spacer(minLength: 48) }
        }
        .transition(.opacity.combined(with: .move(edge: .bottom)))
    }

    private var fill: Color {
        if message.failed { return Ink.failed }
        return message.who == .pet ? Ink.pet : Ink.you
    }
}

private struct TypingDots: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.12)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 4) {
                ForEach(0..<3) { i in
                    Circle().fill(Color.secondary)
                        .frame(width: 6, height: 6)
                        .opacity(0.35 + 0.65 * max(0, sin(t * 5 - Double(i) * 0.9)))
                }
            }
            .frame(height: 17)
        }
        .accessibilityLabel("Thinking")
    }
}

private struct Pill: ButtonStyle {
    var on = false
    var wide = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .labelStyle(.titleAndIcon)
            .foregroundStyle(on ? Ink.accent : .primary)
            .padding(.horizontal, 11).padding(.vertical, wide ? 7 : 5)
            .background(Capsule().fill(on ? Ink.accent.opacity(0.14) : Color.primary.opacity(configuration.isPressed ? 0.12 : 0.06)))
            .contentShape(Capsule())
    }
}
