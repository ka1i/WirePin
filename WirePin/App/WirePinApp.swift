//
//  WirePinApp.swift
//  WirePin
//
//  Created by ka1i on 2026/10/02.
//

import SwiftUI

@main
struct WirePinApp: App {
    @NSApplicationDelegateAdaptor(AppLifecycle.self) private var lifecycle
    @State private var workspaceSelection: WorkspaceSelection?
    @State private var placement = WorkspaceWindowPlacement()

    var body: some Scene {
        Window("隧舟 WirePin", id: "workspace") {
            WorkspaceView(selection: $workspaceSelection, onWindowAttached: placement.attach)
                .windowFullScreenBehavior(.enabled)
        }
        .defaultSize(width: WorkspaceWindowMetrics.minimumFrameWidth, height: WorkspaceWindowMetrics.minimumFrameHeight)
        .windowResizability(.contentMinSize)
        .windowManagerRole(.principal)
        .restorationBehavior(.disabled)
        .commands {
            SidebarCommands()
            WorkspaceCommands(selection: $workspaceSelection)
        }

        MenuBarExtra(isInserted: .constant(!AppLifecycle.isTestHost)) {
            MenuBarPanel(selection: $workspaceSelection)
        } label: {
            Image("WirePinMenuBarIcon")
                .renderingMode(.template)
                .accessibilityLabel("WirePin")
                .accessibilityIdentifier("menu.status")
        }
        .menuBarExtraStyle(.window)
    }
}
