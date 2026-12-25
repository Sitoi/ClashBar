import Foundation

enum StartupMode: String, CaseIterable {
    case local
    case dashboard

    var titleKey: String {
        self == .dashboard ? "ui.startup.dashboard" : "ui.startup.local"
    }
}

enum MachineConnectionStatus: Equatable {
    case unknown
    case checking
    case connected(version: String)
    case failed(reason: String)

    var isConnected: Bool {
        if case .connected = self {
            return true
        }
        return false
    }
}

@MainActor
final class RemoteMachineStore: ObservableObject {
    private static let startupModeKey = "clashbar.startup.mode"
    private static let storageKey = "clashbar.remote.machines"
    private static let activeTargetKey = "clashbar.remote.active_target_id"

    private let defaults: UserDefaults
    private let session: URLSession

    @Published var startupMode: StartupMode? {
        didSet { self.defaults.set(self.startupMode?.rawValue, forKey: Self.startupModeKey) }
    }

    /// Never fall back to the local controller in dashboard mode.
    var dashboardMachine: RemoteMachine? {
        if case let .remote(machine) = self.activeTarget { return machine }
        return self.machines.first
    }

    @Published var machines: [RemoteMachine] = []
    @Published var activeTargetID: UUID?
    @Published var machineStatuses: [UUID: MachineConnectionStatus] = [:]

    private struct Probe {
        let generation: Int
        let previousStatus: MachineConnectionStatus
        let task: Task<MachineConnectionStatus, Never>
    }

    private var connectivityTimer: Task<Void, Never>?
    private var probes: [UUID: Probe] = [:]
    private var nextProbeGeneration = 0

    var activeTarget: MachineTarget {
        guard let id = self.activeTargetID,
              let machine = self.machines.first(where: { $0.id == id })
        else {
            return .local
        }
        return .remote(machine)
    }

    init(session: URLSession, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.session = session
        self.startupMode = defaults.string(forKey: Self.startupModeKey).flatMap(StartupMode.init(rawValue:))
        self.machines = Self.loadMachines(from: defaults)
        self.activeTargetID = Self.loadActiveTargetID(from: defaults)
    }

    deinit {
        connectivityTimer?.cancel()
        for probe in probes.values {
            probe.task.cancel()
        }
    }

    func addMachine(_ machine: RemoteMachine) {
        self.machines.append(machine)
        self.persist()
    }

    func updateMachine(_ machine: RemoteMachine) {
        guard let index = self.machines.firstIndex(where: { $0.id == machine.id }) else { return }
        self.cancelProbe(for: machine.id)
        self.machines[index] = machine
        self.machineStatuses[machine.id] = .unknown
        self.persist()
    }

    func removeMachine(id: UUID) {
        self.cancelProbe(for: id)
        self.machineStatuses.removeValue(forKey: id)
        self.machines.removeAll { $0.id == id }
        if self.activeTargetID == id {
            self.activeTargetID = nil
            self.persistActiveTarget()
        }
        self.persist()
    }

    func selectTarget(_ target: MachineTarget) {
        switch target {
        case .local:
            self.activeTargetID = nil
        case let .remote(machine):
            self.activeTargetID = machine.id
        }
        self.persistActiveTarget()
    }

    func resetActiveTarget() {
        self.activeTargetID = nil
        self.persistActiveTarget()
    }

    func statusFor(_ id: UUID) -> MachineConnectionStatus {
        self.machineStatuses[id] ?? .unknown
    }

    func checkAllConnectivity() {
        for machine in self.machines {
            self.checkConnectivity(for: machine)
        }
    }

    func checkConnectivity(for machine: RemoteMachine) {
        _ = self.startProbe(for: machine)
    }

    @discardableResult
    func refreshConnectivity(for machine: RemoteMachine) async -> MachineConnectionStatus {
        await self.startProbe(for: machine).value
    }

    func startPeriodicConnectivityChecks() {
        self.stopPeriodicConnectivityChecks()
        self.checkAllConnectivity()
        self.connectivityTimer = Task { [weak self] in
            while !Task.isCancelled {
                guard await (try? Task.sleep(nanoseconds: 5_000_000_000)) != nil else { return }
                self?.checkAllConnectivity()
            }
        }
    }

    func stopPeriodicConnectivityChecks() {
        self.connectivityTimer?.cancel()
        self.connectivityTimer = nil
        for (id, probe) in self.probes {
            probe.task.cancel()
            self.machineStatuses[id] = probe.previousStatus
        }
        self.probes.removeAll()
    }

    private func startProbe(for machine: RemoteMachine) -> Task<MachineConnectionStatus, Never> {
        guard self.machines.contains(machine) else { return Task { .unknown } }

        if let probe = self.probes[machine.id] { return probe.task }
        let previousStatus = self.statusFor(machine.id)
        self.nextProbeGeneration += 1
        let generation = self.nextProbeGeneration
        self.machineStatuses[machine.id] = .checking

        let session = self.session
        let task = Task { [weak self] in
            let status = await Self.probe(machine: machine, session: session)
            guard let self, !Task.isCancelled,
                  self.probes[machine.id]?.generation == generation,
                  self.machines.contains(machine)
            else { return status }

            if self.machineStatuses[machine.id] != status {
                self.machineStatuses[machine.id] = status
            }
            self.probes[machine.id] = nil
            return status
        }
        self.probes[machine.id] = Probe(generation: generation, previousStatus: previousStatus, task: task)
        return task
    }

    private func cancelProbe(for id: UUID) {
        self.probes.removeValue(forKey: id)?.task.cancel()
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(self.machines) else { return }
        self.defaults.set(data, forKey: Self.storageKey)
    }

    private func persistActiveTarget() {
        if let id = self.activeTargetID {
            self.defaults.set(id.uuidString, forKey: Self.activeTargetKey)
        } else {
            self.defaults.removeObject(forKey: Self.activeTargetKey)
        }
    }

    private static func loadMachines(from defaults: UserDefaults) -> [RemoteMachine] {
        guard let data = defaults.data(forKey: storageKey),
              let machines = try? JSONDecoder().decode([RemoteMachine].self, from: data)
        else {
            return []
        }
        return machines
    }

    private static func loadActiveTargetID(from defaults: UserDefaults) -> UUID? {
        guard let string = defaults.string(forKey: activeTargetKey) else { return nil }
        return UUID(uuidString: string)
    }

    private static func probe(machine: RemoteMachine, session: URLSession) async -> MachineConnectionStatus {
        let timeoutInterval: TimeInterval = 4
        let address = machine.controllerAddress
        let base = address.contains("://") ? address : "http://\(address)"
        guard let url = URL(string: "\(base)/version") else {
            return .failed(reason: "Invalid URL")
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = timeoutInterval
        if let secret = machine.secret, !secret.isEmpty {
            request.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
        }

        do {
            let (data, response) = try await session.data(for: request)
            try Task.checkCancellation()

            guard let httpResponse = response as? HTTPURLResponse else {
                return .failed(reason: "No HTTP response")
            }
            if httpResponse.statusCode == 401 {
                return .failed(reason: "Auth failed (401)")
            }
            guard httpResponse.statusCode == 200 else {
                return .failed(reason: "HTTP \(httpResponse.statusCode)")
            }
            guard let info = try? JSONDecoder().decode(VersionInfo.self, from: data) else {
                return .failed(reason: "Invalid /version response")
            }
            return .connected(version: info.version)
        } catch is CancellationError {
            return .unknown
        } catch let error as URLError {
            switch error.code {
            case .cancelled:
                return .unknown
            case .timedOut:
                return .failed(reason: "Timeout")
            case .cannotConnectToHost:
                return .failed(reason: "Connection refused")
            case .networkConnectionLost:
                return .failed(reason: "Connection lost")
            default:
                return .failed(reason: error.localizedDescription)
            }
        } catch {
            return .failed(reason: error.localizedDescription)
        }
    }
}
