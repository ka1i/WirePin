//
//  WirePinApp.swift
//  WirePin
//
//  Created by ka1i on 2026/10/02.
//

import SwiftUI

@main
struct WirePinApp: App {
    @State private var workspaceSelection: WorkspaceSelection?
    @State private var placement = WorkspaceWindowPlacement()

    var body: some Scene {
        Window("隧舟 WirePin", id: "workspace") {
            WorkspaceView(selection: $workspaceSelection, onWindowAttached: placement.attach)
        }
        .defaultSize(width: WorkspaceWindowMetrics.minimumFrameWidth, height: WorkspaceWindowMetrics.minimumFrameHeight)
        .windowResizability(.contentMinSize)
        .restorationBehavior(.disabled)
        .commands {
            SidebarCommands()
        }
    }
}
