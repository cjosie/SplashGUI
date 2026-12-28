import SwiftUI
import AppKit

// One clipboard writer for every "copy the endpoint/config" control.
func copyToClipboard(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}

// Clamp a Double into a closed range, optionally snapping to a step (step <= 0 = clamp only).
// Shared by ServeTab's sampling rows (clamp only) and SliderNumberField (clamp + snap).
func snap(_ v: Double, range: ClosedRange<Double>, step: Double = 0) -> Double {
    let clamped = min(max(v, range.lowerBound), range.upperBound)
    guard step > 0 else { return clamped }
    let snapped = (clamped / step).rounded() * step
    return min(max(snapped, range.lowerBound), range.upperBound)
}

// While Auto is on, a size field shows Auto's value and swallows edits (the field is
// disabled -- the binding just keeps the typed value untouched underneath). Shared by the
// Model tab (context, memory) and the Engine tab (cache size).
func autoAwareText(_ typed: Binding<String>, _ autoValue: String, auto: Bool) -> Binding<String> {
    Binding(
        get: { auto ? autoValue : typed.wrappedValue },
        set: { if !auto { typed.wrappedValue = $0 } }
    )
}

// macOS's grouped FormStyle centers its rows in a fixed ~704pt column, leaving large dead
// margins on a wide window. These keep the grouped-form look (header + rounded card) while
// letting the cards fill the detail column.
struct SettingsPage<Content: View>: View {
    private let content: Content
    private let spacing: CGFloat

    init(spacing: CGFloat = 20, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: spacing) {
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
        }
        // NSHostingView never resigns the field editor when a click lands on a non-control
        // area, so a focused field's ring stayed lit after clicking elsewhere. A tap that no
        // control consumed (fields, buttons and toggles eat their own clicks) ends editing --
        // matching AppKit: empty space deselects, clicking another control behaves natively.
        .onTapGesture {
            NSApp.keyWindow?.makeFirstResponder(nil)
        }
    }
}

// An editable list of strings (host names, origins, NAME=VALUE sampling defaults): one row per
// entry with a remove control, plus Add. Empty rows are harmless -- the launch path trims and
// drops them -- so the editor does not fight the user mid-keystroke. The placeholder is prefixed
// with "e.g." so an added-but-empty row reads as a hint, not a stored value.
struct StringListEditor: View {
    let title: String
    let prompt: String
    @Binding var values: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.callout)
            if values.isEmpty {
                Text("none")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            // Index-keyed on purpose: the rows carry no per-row @State, and a UUID-wrapper
            // synced from [String] in both directions would fight the text field mid-keystroke
            // when values change externally (import, reset) -- not worth it for a 2–4 row list.
            ForEach(values.indices, id: \.self) { i in
                HStack(spacing: 6) {
                    TextField(prompt, text: $values[i])
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.body, design: .monospaced))
                        .frame(maxWidth: 260)
                    Button {
                        values.remove(at: i)
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Remove this entry")
                    .help("Remove this entry")
                }
            }
            Button("Add") { values.append("") }
                .help("Add an entry")
        }
    }
}

// A label + segmented picker row (Model and Serve tabs). `options` pairs display text with the
// value stored; the stored value equal to the engine's default emits no flag at launch.
func pickerRow(_ title: String, _ selection: Binding<String>, options: [(String, String)]) -> some View {
    HStack(spacing: 6) {
        Text(title)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
        Picker(title, selection: selection) {
            ForEach(options, id: \.1) { text, value in
                Text(text).tag(value)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        Spacer()
    }
}

struct SettingsSection<Content: View>: View {
    private let title: String
    private let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.subheadline)
                .fontWeight(.medium)
                .foregroundStyle(.secondary)
                .padding(.leading, 4)
            VStack(alignment: .leading, spacing: 12) {
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Color(nsColor: .separatorColor), lineWidth: 1)
            )
        }
    }
}