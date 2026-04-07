import Foundation
import SwiftUI

struct OrgInfo: Identifiable {
    let id = UUID()
    var key: String
    let region: Region
    let name: String
    let successCount: Int
    var totalDeposits: Double
    var unitPrice: Double
    let periodSuccess: Int
    var billingDate: Date
    var startDate: Date
    var endDate: Date
    var studies: [StudyResponse]

    var studyCount: Int {
        return studies.count
    }
    
    var balance: Double {
        return totalDeposits - totalCost
    }
    
    var totalDepositsString: String {
        return formatAmount(totalDeposits)
    }
    
    var totalCost: Double {
        return studies.reduce(0) {
            return $0 + $1.totalCost
        }
    }
    
    var periodCost: Double {
        return studies.reduce(0) {
            return $0 + $1.periodCost
        }
    }
    
    var totalCostString: String {
        return formatAmount(totalCost)
    }
    
    var balanceString: String {
        return formatAmount(balance)
    }
    
    var balanceColor: Color {
        if balance != 0 {
            return balance > 0 ? Color.greenText : Color.redText
        } else {
            return Color.text
        }
    }
    
    var periodCostString: String {
        return formatAmount(periodCost)
    }
    
    var unitPriceString: String {
        let prices = studies.compactMap { $0.unitPrice ?? unitPrice }
        let uniquePrices = Array(Set(prices)).sorted()
        if uniquePrices.count <= 1 {
            return formatUnitPrice(uniquePrices.first ?? unitPrice)
        }
        return uniquePrices.prefix(5).map { formatUnitPrice($0) }.joined(separator: "/")
    }
    
    var leftSuccessCount: Int {
        return max(Int(balance / unitPrice), 0)
    }
    
    mutating func resetStudyUnitPrice() {
        for i in studies.indices {
            studies[i].unitPrice = unitPrice
        }
    }
}

struct MeasurementInfo: Codable {
    let orgName: String
    let studyID: String
    let successCount: Int
    let failCount: Int
}

// MARK: - LoginResponse Struct
struct LoginResponse: Codable {
    let Token: String
    let RefreshToken: String
}

struct StudyResponse: Codable {
    let Created: UInt
    let ID: String
    let Name: String
    let Description: String
    let StatusID: String
    let Measurements: Int
    var TotalCount: Int?
    var totalSuccessMeasurements: Int?
    var periodSuccessMeasurements: Int?
    var billingSuccessMeasurements: Int?
    var periodBillingSuccessMeasurements: Int?
    var totalFailMeasurements: Int?
    var periodFailMeasurements: Int?
    var billingFailMeasurements: Int?
    var isPerioContainBilling: Bool?
    var unitPrice: Double?
    var periodCost: Double {
        if let isPerioContainBilling = isPerioContainBilling, isPerioContainBilling {
            return (unitPrice ?? 0) * Double(billingSuccessMeasurements ?? 0)
        }
        let periodSuccessMeasurements = periodBillingSuccessMeasurements ?? periodSuccessMeasurements ?? totalSuccessMeasurements ?? 0
        return (unitPrice ?? 0) * Double(periodSuccessMeasurements)
    }
    
    var totalCost: Double {
        let totalCostSuccessMeasurements = billingSuccessMeasurements ?? totalSuccessMeasurements ?? 0
        return (unitPrice ?? 0) * Double(totalCostSuccessMeasurements)
    }

    var statusString: String {
        switch StatusID {
        case "ACTIVE":
             return Localized("study_status_active")
        case "DELETED":
            return Localized("study_status_deleted")
        default:
            return Localized("study_status_invalid")
        }
    }
        
    var createdDateString: String {
        return TimeInterval(Created).toDateString()
    }
    
    var encryptedKey: String {
        return encryptUUID(ID)
    }
    
    mutating func reset() {
        TotalCount = 0
        totalSuccessMeasurements = nil
        periodSuccessMeasurements = nil
        billingSuccessMeasurements = nil
        periodBillingSuccessMeasurements = nil
        periodFailMeasurements = nil
        billingFailMeasurements = nil
        isPerioContainBilling = nil
    }
}

struct MeasurementResponse: Codable {
    let StudyID: String
    let StatusID: String
    var TotalCount: Int?
}

nonisolated struct ErrorResponse: Codable {
    let Code: String
    let Message: String
}

func formatAmount(_ value: Double) -> String {
    let formatter = NumberFormatter()
    formatter.numberStyle = .decimal
    formatter.minimumFractionDigits = 0
    formatter.maximumFractionDigits = 2
    formatter.roundingMode = .halfUp
    formatter.groupingSeparator = ","
    return formatter.string(from: NSNumber(value: value)) ?? "\(value)"
}

func formatUnitPrice(_ value: Double) -> String {
    let formatter = NumberFormatter()
    formatter.numberStyle = .decimal
    formatter.minimumFractionDigits = 1
    formatter.maximumFractionDigits = 2
    formatter.roundingMode = .halfUp
    formatter.groupingSeparator = ","
    return formatter.string(from: NSNumber(value: value)) ?? "\(value)"
}

func encryptUUID(_ key: String) -> String {
    guard key.count >= 8 else { return key }
    
    let prefix = String(key.prefix(4))
    let suffix = String(key.suffix(4))
    
    return "\(prefix)****\(suffix)"
}
