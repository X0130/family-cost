import SwiftUI

@main
struct FamilyRemindApp: App {
    var body: some Scene {
        WindowGroup {
            ChildPetWebView()
                .ignoresSafeArea(.container, edges: .bottom)
        }
    }
}
