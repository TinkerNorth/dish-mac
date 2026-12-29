// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

extension L10n {

    // MARK: - Connections page

    var connections: String {
        catalog.text("Connections")
    }

    var scan: String {
        catalog.text("Scan")
    }

    var scanning: String {
        catalog.text("Scanning…")
    }

    var scanAgain: String {
        catalog.text("Scan again")
    }

    var foundOnNetwork: String {
        catalog.text("Found on network")
    }

    var lookingForPcsOnYourNetwork: String {
        catalog.text("Looking for PCs on your network…")
    }

    var searchingEllipsis: String {
        catalog.text("Searching…")
    }

    var scanningOverMdnsAndBroadcast: String {
        catalog.text("Scanning your network over mDNS and UDP broadcast. PCs appear here as they answer.")
    }

    var noSatellitesFound: String {
        catalog.text("No satellites found")
    }

    var satelliteShowsUpHere: String {
        catalog.text("A PC shows up here once the free Satellite app is running on it and both machines are on the same network.")
    }

    var localNetworkAccessIsOff: String {
        catalog.text("Local Network access is off")
    }

    var noNewPcsFound: String {
        catalog.text("No new PCs found")
    }

    var getSatellite: String {
        catalog.text("Get Satellite")
    }

    var moonlightHosts: String {
        catalog.text("Moonlight hosts")
    }

    var nothingPairedYet: String {
        catalog.text("Nothing paired yet")
    }

    var pairASatelliteAndDishSavesIt: String {
        catalog.text("Pair a satellite and Dish saves it here for next time.")
    }

    var carrying: String {
        catalog.text("Carrying")
    }

    var nothingBoundYet: String {
        catalog.text("Nothing bound yet")
    }

    /// A manifest line: the pad, and the type the binding emulates it as.
    func padAsType(_ pad: String, _ type: String) -> String {
        catalog.format("%@ · as %@", pad, type)
    }

    func moreActionsFor(_ name: String) -> String {
        catalog.format("More actions for %@", name)
    }

    var addAConnection: String {
        catalog.text("Add a connection")
    }

    var manageConnections: String {
        catalog.text("Manage connections")
    }

    var customConnection: String {
        catalog.text("Custom connection")
    }

    var protocolLabel: String {
        catalog.text("Protocol")
    }

    var hostOrIpPlaceholder: String {
        catalog.text("192.168.1.20 or den-pc.local")
    }

    var customConnectionDefaultPortHint: String {
        catalog.text("Default port 9443 for Satellite, 47989 for Moonlight")
    }

    var advancedSection: String {
        catalog.text("Advanced")
    }

    var udpPortLabel: String {
        catalog.text("UDP port")
    }

    var defaultUdpPortPlaceholder: String {
        catalog.text("Default 9876")
    }

    var customAddressEmptyError: String {
        catalog.text("Enter a host name or IP address.")
    }

    var customAddressUnbracketedIpv6Error: String {
        catalog.text("Put IPv6 addresses in brackets when specifying a port, for example [fd00::1]:9443.")
    }

    var customAddressInvalidPortError: String {
        catalog.text("Enter a port number from 1 to 65535.")
    }

    var customAddressInvalidHostError: String {
        catalog.text("Enter a valid IP address or host name.")
    }

    var customAddressSatelliteIpv6Error: String {
        catalog.text("Satellite requires an IPv4 address or local host name. Moonlight hosts support IPv6.")
    }

    func customConnectionNoAnswer(_ host: String, _ software: String) -> String {
        catalog.format("%@ didn’t answer. Check that %@ is running and on the same network.", host, software)
    }

    var forget: String {
        catalog.text("Forget")
    }

    var connect: String {
        catalog.text("Connect")
    }

    var disconnect: String {
        catalog.text("Disconnect")
    }

    var connecting: String {
        catalog.text("Connecting…")
    }

    var pairing: String {
        catalog.text("Pairing…")
    }

    // MARK: - Forget asks first

    func forgetQuestion(_ name: String) -> String {
        catalog.format("Forget %@?", name)
    }

    var pairingKeyIsDeleted: String {
        catalog.text("Its pairing key is deleted. You’ll need the PIN again.")
    }

    func bindingsRideOnIt(_ count: Int) -> String {
        catalog.format("%lld bindings ride on it and will be dropped:", count)
    }
}

extension L10n {

    // MARK: - Link state chips

    var found: String {
        catalog.text("Found")
    }

    var needsPairing: String {
        catalog.text("Needs pairing")
    }

    var offline: String {
        catalog.text("Offline")
    }

    var ready: String {
        catalog.text("Ready")
    }

    var online: String {
        catalog.text("Online")
    }

    var unsteady: String {
        catalog.text("Unsteady")
    }

    // MARK: - Protocol chip

    var satelliteUpdateRecommended: String {
        catalog.text("Satellite update recommended")
    }

    var satelliteUpdateRequiredChip: String {
        catalog.text("Satellite update required")
    }

    var dishUpdateRequiredChip: String {
        catalog.text("Dish update required")
    }
}

extension L10n {

    // MARK: - Discovery sources

    var udpBroadcast: String {
        catalog.text("UDP broadcast")
    }

    var mdns: String {
        catalog.text("mDNS")
    }

    var mdnsAndBroadcast: String {
        catalog.text("mDNS + broadcast")
    }

    var addedByAddress: String {
        catalog.text("added by address")
    }
}

extension L10n {

    // MARK: - Pairing card

    var enterSatellitePin: String {
        catalog.text("Enter the 4-digit PIN shown on the Satellite’s screen.")
    }

    var pairingPinField: String {
        catalog.text("Pairing PIN, 4 digits")
    }

    var cancel: String {
        catalog.text("Cancel")
    }

    var pair: String {
        catalog.text("Pair")
    }

    func pairWith(_ name: String) -> String {
        catalog.format("Pair with %@", name)
    }

    var orWord: String {
        catalog.text("or")
    }

    func typePinOnSatellite(_ name: String) -> String {
        catalog.format("Type this PIN on %@ to approve the pairing.", name)
    }

    var waitingForApproval: String {
        catalog.text("Waiting for approval on the satellite…")
    }

    var approvedConnecting: String {
        catalog.text("Approved. Connecting…")
    }

    var operatorDeclined: String {
        catalog.text("The operator declined the pairing.")
    }

    var noApprovalCodeExpired: String {
        catalog.text("No approval. The code expired.")
    }

    func pairingWindowClosed(_ name: String) -> String {
        catalog.format("Click Open pairing window in Satellite on %@ first, or enter its PIN above.", name)
    }

    func pairingRateLimitedWait(_ name: String, _ seconds: Int) -> String {
        catalog.format("Too many pairing requests on %@. Wait %lld seconds and try again.", name, seconds)
    }

    func pairingRateLimitedMoment(_ name: String) -> String {
        catalog.format("Too many pairing requests on %@. Wait a moment and try again.", name)
    }

    var aboutTwoMinutes: String {
        catalog.text("~2 min")
    }

    func differentSatelliteVersion(_ name: String) -> String {
        catalog.format("%@ is running a different Satellite version. Update both, then pair again.", name)
    }

    func couldNotReach(_ name: String) -> String {
        catalog.format("Couldn’t reach %@. Make sure it’s on and on your network.", name)
    }

    func notApprovedYet(_ name: String) -> String {
        catalog.format("%@ hasn’t approved the pairing yet.", name)
    }

    func pinNotAccepted(_ name: String) -> String {
        catalog.format("That PIN wasn’t accepted. Check the code on %@ and try again.", name)
    }

    func pinBurnedWait(_ name: String, _ seconds: Int) -> String {
        catalog.format("Too many PIN attempts on %@. Wait %lld seconds and check the new code.", name, seconds)
    }

    func pinBurnedRefresh(_ name: String) -> String {
        catalog.format("The PIN on %@ changed after failed attempts. Check the new code and try again.", name)
    }

    var codeChangesOnRefresh: String {
        catalog.text("The code changes if the Satellite screen was refreshed.")
    }
}
