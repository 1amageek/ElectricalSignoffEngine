import Foundation

public enum ElectricalNumericValidation {
    public static func requireFinite(_ value: Double, _ quantity: String) throws {
        guard value.isFinite else {
            throw ElectricalSignoffError.numericFailure("non-finite \(quantity)")
        }
    }
}
