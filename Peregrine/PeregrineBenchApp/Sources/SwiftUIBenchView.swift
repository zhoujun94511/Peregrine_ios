import SwiftUI

struct SwiftUIBenchView: View {
    @State private var showSheet = false
    @State private var capsuleTapped = false

    private let items = ["Alpha Module", "Beta Module", "Gamma Module", "Delta Module"]

    var body: some View {
        List {
            Section("Custom Capsule CTA") {
                HStack {
                    Text(capsuleTapped ? "Capsule Activated" : "Activate Capsule")
                        .font(.headline)
                        .foregroundColor(.white)
                    Spacer()
                    Image(systemName: "arrow.right.circle.fill")
                        .foregroundColor(.white)
                }
                .padding(.vertical, 12)
                .padding(.horizontal, 16)
                .background(RoundedRectangle(cornerRadius: 24).fill(Color.indigo))
                .contentShape(Rectangle())
                .accessibilityIdentifier("swiftui_capsule_cta")
                .onTapGesture {
                    capsuleTapped = true
                    BenchOracle.shared.markVisited("swiftui_capsule_activated")
                }

                Button("Open Nested Sheet") {
                    showSheet = true
                    BenchOracle.shared.markVisited("swiftui_sheet")
                }
                .accessibilityIdentifier("swiftui_open_sheet")
            }

            Section("Declarative Items") {
                ForEach(items, id: \.self) { item in
                    NavigationLink(item) {
                        SwiftUIDetailSubView(itemName: item)
                    }
                }
            }
        }
        .onAppear {
            BenchOracle.shared.markVisited("swiftui_root")
        }
        .sheet(isPresented: $showSheet) {
            SwiftUINestedSheetView(isPresented: $showSheet)
        }
    }
}

private struct SwiftUIDetailSubView: View {
    let itemName: String

    var body: some View {
        VStack(spacing: 16) {
            Text(itemName)
                .font(.title2.bold())
            Text("SwiftUI navigation destination reached.")
                .foregroundColor(.secondary)
        }
        .padding()
        .navigationTitle(itemName)
        .onAppear {
            BenchOracle.shared.markVisited("swiftui_detail")
        }
    }
}

private struct SwiftUINestedSheetView: View {
    @Binding var isPresented: Bool
    @State private var showDeep = false

    var body: some View {
        NavigationView {
            VStack(spacing: 20) {
                Text("Nested SwiftUI Sheet")
                    .font(.headline)
                Button("Advance Inside Sheet") {
                    showDeep = true
                    BenchOracle.shared.markVisited("swiftui_sheet_deep")
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("swiftui_sheet_advance")

                if showDeep {
                    Text("Deep Sheet State Unlocked")
                        .foregroundColor(.green)
                        .bold()
                }
            }
            .padding()
            .navigationTitle("Sheet")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { isPresented = false }
                }
            }
        }
    }
}
