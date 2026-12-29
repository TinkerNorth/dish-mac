// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Owns the 5-phase Moonlight PIN pairing handshake, Apollo OTP pairing,
/// and task/generation cancellation extracted from `MoonlightConnectionManager`.
@MainActor
final class MoonlightPairingCoordinator {

    static let pinRange = 10000
    /// Largest multiple of `pinRange` below `2^16`; rejecting values at or above
    /// this eliminates `+16.7%` modulo bias while staying deterministic for injected RNGs.
    private static let pinRejectionLimit = 60000
    private static let pinMaxAttempts = 64

    enum PhaseOutcome: Equatable {
        case proven(Data)
        case refused(MoonlightPairingFailure)
    }

    private struct PhaseAnswer {
        let reply: MoonlightHttpReply
        let parsed: MoonlightPairReply?
    }

    private let store: MoonlightHostStore
    private let gateway: MoonlightHostGateway
    private let random: (Int) -> Data
    private let nonce: () -> String
    weak var manager: MoonlightConnectionManager?

    var pairingGenerations: [String: Int] = [:]
    var pairingTasks: [String: Task<Bool, Never>] = [:]
    var customPairingTask: Task<Bool, Never>?
    var customPairingHostId: String?

    init(
        store: MoonlightHostStore,
        gateway: MoonlightHostGateway,
        random: @escaping (Int) -> Data,
        nonce: @escaping () -> String
    ) {
        self.store = store
        self.gateway = gateway
        self.random = random
        self.nonce = nonce
    }

    @discardableResult
    func startPairing(_ host: MoonlightHost) -> Task<Bool, Never> {
        manager?.sessions.clearUserDisconnected(host.id)
        if pairingTasks[host.id] != nil {
            cancelPairing(hostId: host.id)
        }
        let generation = pairingGenerations[host.id, default: 0]
        let task = Task { @MainActor [weak self] in
            guard let self else { return false }
            let paired = await pairHost(host)
            if pairingGenerations[host.id, default: 0] == generation {
                pairingTasks.removeValue(forKey: host.id)
                if customPairingHostId == host.id {
                    customPairingHostId = nil
                    customPairingTask = nil
                }
            }
            return paired
        }
        pairingTasks[host.id] = task
        return task
    }

    func startCustomPairing(_ host: MoonlightHost) {
        _ = cancelCustomPairing()
        customPairingHostId = host.id
        customPairingTask = startPairing(host)
    }

    @discardableResult
    func cancelCustomPairing() -> String? {
        let hostId = customPairingHostId
        customPairingHostId = nil
        customPairingTask?.cancel()
        customPairingTask = nil
        if let hostId {
            cancelPairing(hostId: hostId)
        }
        return hostId
    }

    func pairHost(_ host: MoonlightHost) async -> Bool {
        guard let manager else { return false }
        let epoch = manager.epochOf(host.id)
        let generation = pairingGenerations[host.id, default: 0]
        manager.pairingInFlight.insert(host.id)
        defer {
            if pairingGenerations[host.id, default: 0] == generation {
                manager.pairingInFlight.remove(host.id)
            }
        }
        guard !Task.isCancelled else { return false }
        let answering = await answeringNow(host)
        guard stillPairing(host.id, epoch: epoch, generation: generation) else { return false }
        let trusted = await manager.prober.isPaired(answering)
        guard stillPairing(host.id, epoch: epoch, generation: generation) else { return false }
        if trusted {
            manager.markVerified(host.id)
            manager.memory.rememberPaired(answering, paired: true, answeredUniqueId: answering.uniqueId)
            manager.events.send(.paired(answering))
            return true
        }
        return await pair(answering, epoch: epoch, generation: generation)
    }

    func cancelPairing(hostId: String) {
        pairingGenerations[hostId, default: 0] += 1
        pairingTasks[hostId]?.cancel()
        pairingTasks.removeValue(forKey: hostId)
        manager?.pairingInFlight.remove(hostId)
        if customPairingHostId == hostId {
            customPairingHostId = nil
            customPairingTask?.cancel()
            customPairingTask = nil
        }
    }

    func pairWithApolloOtp(host: MoonlightHost, pin: String, passphrase: String, clientName: String) async -> Bool {
        guard let manager else { return false }
        manager.sessions.clearUserDisconnected(host.id)
        let req = MoonlightUrls.apolloOtpPair(
            host.endpoint,
            uniqueId: manager.uniqueId,
            pin: pin,
            passphrase: passphrase,
            clientName: clientName,
            nonce: nonce()
        )
        let reply = await gateway.getPlain(req, timeout: MoonlightHttpTransport.plainTimeout)
        guard reply.ok, MoonlightXml.pairReply(reply.body)?.paired == true else {
            manager.events.send(.pairingFailed(host: host, reason: refusal(1, .notConfirmed, reply)))
            return false
        }
        let answering = await answeringNow(host)
        manager.markVerified(answering.id)
        manager.memory.rememberPaired(answering, paired: true, answeredUniqueId: answering.uniqueId)
        manager.events.send(.paired(answering))
        return true
    }

    static func asciiFromHex(_ hex: String) -> String? {
        hexDecode(hex).flatMap { String(bytes: $0, encoding: .ascii) }
    }

    // MARK: - 5-Phase Handshake

    private func stillPairing(_ hostId: String, epoch: Int, generation: Int) -> Bool {
        guard let manager else { return false }
        return !Task.isCancelled && !manager.forgottenSince(hostId, epoch) && pairingGenerations[hostId, default: 0] == generation
    }

    private func answeringNow(_ host: MoonlightHost) async -> MoonlightHost {
        let answered = await manager?.prober.plainServerInfo(host.endpoint)?.uniqueId ?? ""
        var answering = host
        answering.uniqueId = answered.isEmpty ? (store.host(id: host.id)?.uniqueId ?? "") : answered
        return answering
    }

    private func pair(_ host: MoonlightHost, epoch: Int, generation: Int) async -> Bool {
        guard let manager else { return false }
        guard let identity = manager.identity else {
            manager.events.send(.pairingFailed(
                host: host,
                reason: MoonlightPairingFailure(phase: 1, kind: .noIdentity, httpStatus: 0, hostSaid: "")
            ))
            return false
        }
        let pin = randomPin()
        manager.events.send(.pairingPinReady(host: host, pin: pin))
        var pairing = MoonlightPairing(identity: identity, pin: pin, random: random)
        let outcome = await runPhases(host.endpoint, pairing: &pairing, identity: identity, uniqueId: manager.uniqueId)
        guard stillPairing(host.id, epoch: epoch, generation: generation) else { return false }
        switch outcome {
        case let .proven(der):
            gateway.pinProven(hostId: host.id, certificateDER: der)
            manager.markVerified(host.id)
            manager.memory.rememberPaired(host, paired: true, answeredUniqueId: host.uniqueId)
            manager.events.send(.paired(host))
            return true
        case let .refused(failure):
            manager.events.send(.pairingFailed(host: host, reason: failure))
            return false
        }
    }

    private func ask(
        _ endpoint: MoonlightEndpoint,
        _ params: [(String, String)],
        timeout: TimeInterval = MoonlightHttpTransport.plainTimeout
    ) async -> PhaseAnswer {
        let reply = await gateway.getPlain(MoonlightUrls.pair(endpoint, tls: false, params: params, nonce: nonce()), timeout: timeout)
        return PhaseAnswer(reply: reply, parsed: MoonlightXml.pairReply(reply.body))
    }

    private func refusal(_ phase: Int, _ kind: MoonlightPairingFailure.Kind, _ reply: MoonlightHttpReply) -> MoonlightPairingFailure {
        MoonlightPairingFailure(
            phase: phase,
            kind: kind,
            httpStatus: reply.status,
            hostSaid: MoonlightXml.status(reply.body)?.message ?? ""
        )
    }

    private func runPhases(
        _ endpoint: MoonlightEndpoint,
        pairing: inout MoonlightPairing,
        identity: MoonlightPairingIdentity,
        uniqueId: String
    ) async -> PhaseOutcome {
        let der: Data
        switch await phaseOne(endpoint, pairing: &pairing, uniqueId: uniqueId) {
        case let .refused(failure): return .refused(failure)
        case let .proven(proved): der = proved
        }
        guard !Task.isCancelled else { return cancelledOutcome(phase: 1, kind: .noCertificate) }
        if let failure = await phaseTwo(endpoint, pairing: &pairing, uniqueId: uniqueId) {
            return .refused(failure)
        }
        guard !Task.isCancelled else { return cancelledOutcome(phase: 2, kind: .noChallengeResponse) }
        if let failure = await phaseThree(endpoint, pairing: &pairing, identity: identity, uniqueId: uniqueId) {
            return .refused(failure)
        }
        guard !Task.isCancelled else { return cancelledOutcome(phase: 3, kind: .noPairingSecret) }
        if let failure = await phaseFour(endpoint, pairing: &pairing, uniqueId: uniqueId) {
            return .refused(failure)
        }
        guard !Task.isCancelled else { return cancelledOutcome(phase: 4, kind: .notConfirmed) }
        return await phaseFive(endpoint, certificateDER: der, uniqueId: uniqueId)
    }

    private func cancelledOutcome(phase: Int, kind: MoonlightPairingFailure.Kind) -> PhaseOutcome {
        .refused(MoonlightPairingFailure(phase: phase, kind: kind, httpStatus: 0, hostSaid: ""))
    }

    private func phaseOne(_ endpoint: MoonlightEndpoint, pairing: inout MoonlightPairing, uniqueId: String) async -> PhaseOutcome {
        let answer = await ask(endpoint, pairing.phase1Params(uniqueId: uniqueId), timeout: MoonlightHttpTransport.pinTimeout)
        guard let pem = answer.parsed?.plainCert.flatMap(Self.asciiFromHex),
              pairing.onPhase1(serverCertificatePem: pem),
              let der = MoonlightCertificate.der(fromPem: pem) else
        {
            return .refused(refusal(1, .noCertificate, answer.reply))
        }
        return .proven(der)
    }

    private func phaseTwo(
        _ endpoint: MoonlightEndpoint,
        pairing: inout MoonlightPairing,
        uniqueId: String
    ) async -> MoonlightPairingFailure? {
        guard let params = pairing.phase2Params(uniqueId: uniqueId) else { return refusal(2, .noChallengeResponse, .unreachable) }
        let answer = await ask(endpoint, params)
        guard let challenge = answer.parsed?.challengeResponse, pairing.onPhase2(challengeResponseHex: challenge) else {
            return refusal(2, .noChallengeResponse, answer.reply)
        }
        return nil
    }

    private func phaseThree(
        _ endpoint: MoonlightEndpoint,
        pairing: inout MoonlightPairing,
        identity: MoonlightPairingIdentity,
        uniqueId: String
    ) async -> MoonlightPairingFailure? {
        guard let params = pairing.phase3Params(uniqueId: uniqueId) else { return refusal(3, .noPairingSecret, .unreachable) }
        let answer = await ask(endpoint, params)
        guard let secret = answer.parsed?.pairingSecret else { return refusal(3, .noPairingSecret, answer.reply) }
        guard pairing.onPhase3(pairingSecretHex: secret, verifier: identity) else { return refusal(3, .hostNotAuthentic, answer.reply) }
        return nil
    }

    private func phaseFour(
        _ endpoint: MoonlightEndpoint,
        pairing: inout MoonlightPairing,
        uniqueId: String
    ) async -> MoonlightPairingFailure? {
        guard let params = pairing.phase4Params(uniqueId: uniqueId) else { return refusal(4, .notConfirmed, .unreachable) }
        let answer = await ask(endpoint, params)
        guard answer.parsed?.paired == true else { return refusal(4, .notConfirmed, answer.reply) }
        return nil
    }

    private func phaseFive(_ endpoint: MoonlightEndpoint, certificateDER der: Data, uniqueId: String) async -> PhaseOutcome {
        let request = MoonlightUrls.pair(endpoint, tls: true, params: MoonlightPairing.phase5Params(uniqueId: uniqueId), nonce: nonce())
        let reply = await gateway.getSecureTrusting(request, certificateDER: der)
        guard MoonlightXml.pairReply(reply.body)?.paired == true else { return .refused(refusal(5, .notConfirmed, reply)) }
        return .proven(der)
    }

    static func generatePin(using random: (Int) -> Data) -> String {
        var lastValue = 0
        for _ in 0 ..< pinMaxAttempts {
            let bytes = [UInt8](random(2))
            let value = Int(bytes.first ?? 0) << 8 | Int(bytes.dropFirst().first ?? 0)
            lastValue = value
            if value < pinRejectionLimit {
                return String(format: "%04d", locale: Locale(identifier: "en_US_POSIX"), value % pinRange)
            }
        }
        return String(format: "%04d", locale: Locale(identifier: "en_US_POSIX"), lastValue % pinRange)
    }

    private func randomPin() -> String {
        Self.generatePin(using: random)
    }
}
