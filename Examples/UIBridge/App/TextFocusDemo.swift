import SwiftUI
import UIKit

/// Native text inputs with real trailing controls, for UITesting focus regressions.
struct TextFocusDemo: View {
    @State private var query = ""
    @State private var text = "Seed"
    @State private var accessoryTaps = 0
    @State private var notes = "First line\nSecond line\nFinal line"

    var body: some View {
        ScrollView {
          VStack(spacing: 20) {
            Text("Text input focus").accessibilityIdentifier("focusHeading")
            SearchFocusProbe(query: $query, accessoryTaps: $accessoryTaps).frame(height: 56)
            Text("Query: \(query)").accessibilityIdentifier("queryValue")
            AccessoryFocusProbe(text: $text, accessoryTaps: $accessoryTaps).frame(height: 44)
            Text("Value: \(text)").accessibilityIdentifier("fieldValue")
            Text("Accessory taps: \(accessoryTaps)").accessibilityIdentifier("accessoryTaps")
            TextEditor(text: $notes).frame(height: 120).accessibilityIdentifier("focusNotes")
            Text("Notes: \(notes)").accessibilityIdentifier("notesValue")
            Spacer()
          }
          .padding()
        }
    }
}

private struct SearchFocusProbe: UIViewRepresentable {
    @Binding var query: String
    @Binding var accessoryTaps: Int
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> UISearchBar {
        let view = UISearchBar()
        view.searchTextField.accessibilityIdentifier = "focusSearch"
        view.showsBookmarkButton = true
        view.delegate = context.coordinator
        return view
    }
    func updateUIView(_ view: UISearchBar, context: Context) {
        context.coordinator.owner = self
        if view.text != query { view.text = query }
    }
    final class Coordinator: NSObject, UISearchBarDelegate {
        var owner: SearchFocusProbe
        init(_ owner: SearchFocusProbe) { self.owner = owner }
        func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) { owner.query = searchText }
        func searchBarBookmarkButtonClicked(_ searchBar: UISearchBar) { owner.accessoryTaps += 1 }
    }
}

private struct AccessoryFocusProbe: UIViewRepresentable {
    @Binding var text: String
    @Binding var accessoryTaps: Int
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> UITextField {
        let view = UITextField()
        view.accessibilityIdentifier = "focusText"
        view.borderStyle = .roundedRect
        view.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged)
        let accessory = UIButton(type: .system)
        accessory.setTitle("Action", for: .normal)
        accessory.accessibilityIdentifier = "textAccessory"
        accessory.frame = CGRect(x: 0, y: 0, width: 76, height: 44)
        accessory.addTarget(context.coordinator, action: #selector(Coordinator.accessory), for: .touchUpInside)
        view.rightView = accessory
        view.rightViewMode = .always
        return view
    }
    func updateUIView(_ view: UITextField, context: Context) {
        context.coordinator.owner = self
        if view.text != text { view.text = text }
    }
    final class Coordinator: NSObject {
        var owner: AccessoryFocusProbe
        init(_ owner: AccessoryFocusProbe) { self.owner = owner }
        @objc func changed(_ field: UITextField) { owner.text = field.text ?? "" }
        @objc func accessory() { owner.accessoryTaps += 1 }
    }
}
