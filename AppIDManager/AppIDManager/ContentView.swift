import SwiftUI

struct ContentView: View {
    @State private var selection = 0

    var body: some View {
        TabView(selection: $selection) {
            DashboardView(selection: $selection)
                .tabItem { Label("管家", systemImage: "gauge.with.dots.needle.50percent") }
                .tag(0)
            InspectionView(selection: $selection)
                .tabItem { Label("IPA 体检", systemImage: "stethoscope") }
                .tag(1)
            APKInspectionView()
                .tabItem { Label("APK 体检", systemImage: "shippingbox") }
                .tag(2)
            CertificateView()
                .tabItem { Label("证书", systemImage: "seal") }
                .tag(3)
            SettingsView()
                .tabItem { Label("设置", systemImage: "gearshape") }
                .tag(4)
        }
        .tint(Color(red: 0.55, green: 0.45, blue: 1.0))
    }
}
