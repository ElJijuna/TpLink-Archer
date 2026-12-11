import Foundation
@main struct BootRecoveryProductionTests {
    static func main(){precondition(!BootSessionStore.recoveryTransactionsAvailable);print("Production recovery: disabled; test mint API unavailable")}
}
