// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishAtomics
import Foundation

/// The job of the thread a tracked lock is taken on. A queue is marked where
/// it is made and an owned thread where it starts; only LOCK_STATS reads it.
package enum ThreadRole: Int, CaseIterable {
    /// GameController's handler queue.
    case input
    /// The Direct readers: the HID reader's thread and the XUSB reader's queue.
    case hidReader
    /// The satellite's dedicated UDP sender thread.
    case send
    /// The satellite's receive loop.
    case receive
    /// The satellite's heartbeat and the Moonlight session's tick.
    case heartbeat
    /// The dedicated pad feedback actuation queue.
    case feedback
    /// The main thread, and so the main actor.
    case main
    /// The down lanes: the decode queue and the output device's IO thread.
    case audioDecode
    /// The microphone: the input device's IO thread and the encode queue.
    case audioCapture
    /// The Moonlight control socket's queue.
    case moonlightUdp
    /// The protocol-6 screen/sound UDP media lane receive loop.
    case mediaReceive
    /// The protocol-6 VideoToolbox decode queue.
    case videoDecode
    /// The off-main RT Metal presentation thread (`THREAD_TIME_CONSTRAINT_POLICY`).
    case videoRender
    /// The protocol-6 PC sound decode queue and DefaultOutput AudioUnit IO thread.
    case screenAudio
    /// Anything unmarked.
    case other

    package var name: String {
        switch self {
        case .input: "Input"
        case .hidReader: "HidReader"
        case .send: "Send"
        case .receive: "Receive"
        case .heartbeat: "Heartbeat"
        case .feedback: "Feedback"
        case .main: "Main"
        case .audioDecode: "AudioDecode"
        case .audioCapture: "AudioCapture"
        case .moonlightUdp: "MoonlightUdp"
        case .mediaReceive: "MediaReceive"
        case .videoDecode: "VideoDecode"
        case .videoRender: "VideoRender"
        case .screenAudio: "ScreenAudio"
        case .other: "Other"
        }
    }

    /// A serial queue that runs as this role, draining ObjC autoreleases after
    /// every work item so long-running media/input queues never accumulate objects.
    package func queue(label: String, qos: DispatchQoS) -> DispatchQueue {
        let made = DispatchQueue(label: label, qos: qos, autoreleaseFrequency: .workItem)
        mark(made)
        return made
    }

    package func mark(_ queue: DispatchQueue) {
        #if LOCK_STATS
        queue.setSpecific(key: threadRoleKey, value: self)
        #endif
    }

    /// The calling thread runs as this role from now on: a thread the app
    /// owns, or a device's IO thread, never a queue's worker.
    package func enterThread() {
        #if LOCK_STATS
        LockThreadState.enter(role: self)
        #endif
    }

    /// Requests macOS `THREAD_TIME_CONSTRAINT_POLICY` on the calling thread.
    @discardableResult
    package static func enterTimeConstraint(periodNs: UInt64, computationCapNs: UInt64 = 2_000_000) -> Bool {
        dish_enter_time_constraint(periodNs, computationCapNs)
    }
}

/// Marks a call that can block or enter the kernel; a LOCK_STATS build
/// counts it and every tracked lock held across it.
func blockingRegion(_ name: StaticString) {
    #if LOCK_STATS
    LockThreadState.current().noteBlocking(lockStatsRegionId(name))
    #endif
}
