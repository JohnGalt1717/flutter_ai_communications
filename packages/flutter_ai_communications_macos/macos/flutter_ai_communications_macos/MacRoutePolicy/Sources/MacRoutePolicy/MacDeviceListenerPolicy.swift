import Foundation

/// Which per-device `kAudioDevicePropertyDeviceIsAlive` listeners to add and
/// remove.
public struct MacDeviceListenerPlan: Equatable, Sendable {
    /// Devices that appeared and need a listener.
    public let add: Set<UInt32>
    /// Devices that left and no longer need one.
    public let remove: Set<UInt32>
}

/// Keeps one liveness listener per listed device, no more and no fewer: a
/// device that appears is listened to, and a device that leaves is released, so
/// the watch leaks no listener for an object Core Audio has destroyed.
public enum MacDeviceListenerPolicy {
    /// `observed` holds the device IDs a listener is registered on, `present`
    /// the device IDs Core Audio lists now.
    public static func plan(
        observed: Set<UInt32>,
        present: Set<UInt32>
    ) -> MacDeviceListenerPlan {
        MacDeviceListenerPlan(
            add: present.subtracting(observed),
            remove: observed.subtracting(present)
        )
    }
}
