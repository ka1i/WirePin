import Darwin
import Foundation
import OSLog
import WirePinCore

enum HelperRuntime {
    struct Environment: Sendable {
        let effectiveUID: @Sendable () -> UInt32
        let loadBinding: @Sendable () throws -> HelperTrustBinding
        let validateSelf: @Sendable (HelperTrustBinding) throws -> Void
        let bootSessionID: @Sendable () throws -> UUID
        let now: @Sendable () throws -> UInt64
        let serve: @Sendable (HelperTrustBinding, UUID, UInt32, @escaping @Sendable () throws -> UInt64) throws -> Void
        let maintain: @Sendable (HelperMaintenanceRequest) -> HelperMaintenanceReceipt
        let install: @Sendable (FirstInstallRequest) -> FirstInstallReceipt
        let writeReceipt: @Sendable (Data) -> Void

        init(effectiveUID: @escaping @Sendable () -> UInt32,
             loadBinding: @escaping @Sendable () throws -> HelperTrustBinding,
             validateSelf: @escaping @Sendable (HelperTrustBinding) throws -> Void,
             bootSessionID: @escaping @Sendable () throws -> UUID,
             now: @escaping @Sendable () throws -> UInt64,
             serve: @escaping @Sendable (HelperTrustBinding, UUID, UInt32, @escaping @Sendable () throws -> UInt64) throws -> Void,
             install: @escaping @Sendable (FirstInstallRequest) -> FirstInstallReceipt = { HelperInstallationTransaction().install($0) },
             maintain: @escaping @Sendable (HelperMaintenanceRequest) -> HelperMaintenanceReceipt = { HelperMaintenanceService().perform($0) },
             writeReceipt: @escaping @Sendable (Data) -> Void = { FileHandle.standardOutput.write($0) }) {
            self.effectiveUID = effectiveUID
            self.loadBinding = loadBinding
            self.validateSelf = validateSelf
            self.bootSessionID = bootSessionID
            self.now = now
            self.serve = serve
            self.maintain = maintain
            self.install = install
            self.writeReceipt = writeReceipt
        }

        static var live: Self {
            live(installation: try! HelperInstallation(appIdentifier: HelperServiceIdentity.appIdentifier))
        }

        static func live(installation: HelperInstallation) -> Self {
            let store = ProtectedBindingStore(installation: installation)
            return Self(effectiveUID: { geteuid() }, loadBinding: { try store.load() },
                        validateSelf: { try RunningCodeIdentity.validateSelf(against: $0) },
                        bootSessionID: { try SystemContinuousClock.bootSessionID() },
                        now: { try SystemContinuousClock.continuousNanoseconds() }, serve: { binding, boot, uid, now in
                let stopped = DispatchSemaphore(value: 0)
                let journal = HelperEventJournal(path: installation.bindingDirectoryPath)
                journal.record(.started)
                let configurations = ConfigurationStore(installation: installation)
                let tunnels = TunnelService(environment: TunnelEngine(installation: installation).environment(store: configurations))
                let service = HealthService(bootSessionID: boot, helperEffectiveUID: uid, now: now, runtimeVersions: {
                    try? WireGuardRuntime.load(directory: URL(fileURLWithPath: installation.bindingDirectoryPath + "/tools")).versions
                })
                let transport = try HelperListener(listener: NSXPCListener(machServiceName: installation.serviceLabel),
                                                   binding: binding, loadBinding: { try store.load() }, service: service,
                                                   configurationService: ConfigurationService(store: configurations, bootSessionID: boot, now: now,
                                                       deleteConfiguration: { name, body in try tunnels.deleteConfiguration(name, body: body) },
                                                       record: { event, name, action in journal.record(event, interface: name, action: action) }),
                                                   tunnelService: tunnels, journal: journal,
                                                   onStop: { stopped.signal() })
                HelperDiagnosticJournal.record(.started, installation: installation)
                transport.activate()
                stopped.wait()
                withExtendedLifetime(transport) {}
            })
        }
    }

    static func run(arguments: [String], environment injected: Environment? = nil) -> Int32 {
        if arguments.count == 3, arguments[1] == "--maintain" {
            guard arguments[2].utf8.count <= 32_768, let data = Data(base64Encoded: arguments[2]),
                  let request = try? HelperMaintenanceCodec.decodeRequest(data) else { return EX_USAGE }
            let environment = injected ?? .live
            let receipt = environment.effectiveUID() == 0 ? environment.maintain(request)
                : HelperMaintenanceReceipt(requestID: request.authorization.requestID, operation: request.operation, outcome: .rejected)
            guard var output = try? HelperMaintenanceCodec.encodeReceipt(receipt) else { return EX_SOFTWARE }
            output.append(10)
            environment.writeReceipt(output)
            return EX_OK
        }
        if arguments.count == 3, arguments[1] == "--install" {
            guard arguments[2].utf8.count <= 32_768, let data = Data(base64Encoded: arguments[2]),
                  let request = try? JSONDecoder().decode(FirstInstallRequest.self, from: data) else { return EX_USAGE }
            let environment = injected ?? .live
            let receipt = environment.effectiveUID() == 0 ? environment.install(request)
                : FirstInstallReceipt(requestID: request.requestID, outcome: .rejected)
            if injected == nil, receipt.outcome == .installed {
                HelperDiagnosticJournal.record(.installed, installation: request.installation)
                HelperEventJournal(path: request.installation.bindingDirectoryPath).record(.helperInstalled)
            }
            guard var output = try? JSONEncoder().encode(receipt) else { return EX_SOFTWARE }
            output.append(10)
            environment.writeReceipt(output)
            return EX_OK
        }
        let installation: HelperInstallation
        if arguments.count == 1 {
            installation = try! HelperInstallation(appIdentifier: HelperServiceIdentity.appIdentifier)
        } else if arguments.count == 3, arguments[1] == "--serve",
                  let selected = try? HelperInstallation(appIdentifier: arguments[2]) {
            installation = selected
        } else { return EX_USAGE }
        let environment = injected ?? .live(installation: installation)
        let uid = environment.effectiveUID()
        guard uid == 0 else { return EX_NOPERM }
        do {
            let binding = try environment.loadBinding()
            guard binding.app.signingIdentifier == installation.appIdentifier else { throw HelperTrustError.invalidBinding }
            try environment.validateSelf(binding)
            let boot = try environment.bootSessionID()
            _ = try environment.now()
            try environment.serve(binding, boot, uid, environment.now)
            return EX_OK
        } catch {
            if injected == nil { HelperDiagnosticJournal.record(.startupRejected, installation: installation) }
            Logger(subsystem: HelperServiceIdentity.helperIdentifier, category: "startup").error("Helper startup rejected.")
            return EX_CONFIG
        }
    }
}
