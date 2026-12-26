import Darwin

/// An unavailable sample is not a measurement of zero, including on the first tick.
enum MetricAvailability: Sendable {
    case available, unsupported, permissionDenied, temporarilyUnavailable, notApplicable, collectionFailed

    static func failure(_ code: Int32) -> Self {
        switch code {
        case EACCES, EPERM: .permissionDenied
        case ENOTSUP, ENOENT, ENOSYS: .unsupported
        case ESRCH, EAGAIN, EINTR: .temporarilyUnavailable
        default: .collectionFailed
        }
    }
}

struct Metric<Value: Sendable>: Sendable {
    let value: Value?
    let availability: MetricAvailability

    private init(_ value: Value?, _ availability: MetricAvailability) {
        self.value = value
        self.availability = availability
    }

    static func available(_ value: Value) -> Self { Self(value, .available) }
    static func unavailable(_ reason: MetricAvailability) -> Self {
        precondition(reason != .available)
        return Self(nil, reason)
    }

    func map<T>(_ transform: (Value) -> T) -> Metric<T> {
        guard let value else { return .unavailable(availability) }
        return .available(transform(value))
    }

    func flatMap<T>(_ transform: (Value) -> Metric<T>) -> Metric<T> {
        guard let value else { return .unavailable(availability) }
        return transform(value)
    }
}

extension Metric: Equatable where Value: Equatable {}
