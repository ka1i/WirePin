//
//  WirePinApp.swift
//  WirePin
//
//  Created by ka1i on 2026/10/02.
//

import SwiftUI
import WirePinCore

@main
struct WirePinApp: App {
    @NSApplicationDelegateAdaptor(AppLifecycle.self) private var lifecycle
    @State private var workspaceSelection: WorkspaceSelection?
    @State private var placement = WorkspaceWindowPlacement()
    @State private var model = ApplicationModel.shared

    var body: some Scene {
        Window("隧舟 WirePin", id: "workspace") {
            WorkspaceView(selection: $workspaceSelection, onWindowAttached: placement.attach, model: model)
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
            MenuBarPanel(selection: $workspaceSelection, model: model)
        } label: {
            MenuBarStatusLabel(state: model.tunnel.state, tone: statusTone)
        }
        .menuBarExtraStyle(.window)
    }

    private var statusTone: StatusTone {
        StatusTone.tunnel(for: model.tunnel.state, observation: model.statusObservation,
            health: model.helper.health.displayState)
    }
}
