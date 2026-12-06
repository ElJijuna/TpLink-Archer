import Foundation

// Correlated diagnostics only. Neither the store nor a boot connection accepts
// this value as permission to clear DIRTY, reset hardware, or reuse a lease.
struct BootRecoveryAssessment {
    let previousRecordSHA256:String
    let previousGeneration:UInt64
    let previousBinding:BootDeviceBinding
    let candidateDeviceID:UInt64
    let candidateBinding:BootDeviceBinding
    let classification:BootControlsObservation.Classification
    let readMicroseconds:UInt64
    fileprivate init(previous:BootSessionSnapshot,device:BootUSBDevice,report:BootControlsObservation) throws {
        guard let binding=previous.binding,let digest=previous.recordSHA256 else {throw BootRecoveryAssessmentError.invalidRecord}
        previousRecordSHA256=digest;previousGeneration=previous.generation;previousBinding=binding
        candidateDeviceID=device.id;candidateBinding=try report.identity.deviceBinding()
        classification=report.classification;readMicroseconds=report.elapsedMicroseconds
    }
    // Synchronous: run on a worker. Existing connector ownership remains with the
    // caller. Failure never changes the journal; connector errors close itself.
    static func inspect(store:BootSessionStore,observation:BootUSBObservation,connection:BootMetadataConnection) throws -> Self {
        let previous=try store.snapshot()
        guard previous.phase == .dirty,!previous.hasActiveLease,previous.generation>0,
              let prior=previous.binding,previous.recordSHA256 != nil else {throw BootRecoveryAssessmentError.invalidRecord}
        return try observation.inspectWiFi(priorInterface:prior.registryID) { device in
            let report=try connection.observeBootControls(),binding=try report.identity.deviceBinding()
            guard device.mode == .wifi,device.interfaces.contains(binding.registryID),
                  binding.registryID != prior.registryID,binding.serviceInstance != prior.serviceInstance else {throw BootRecoveryAssessmentError.wrongCandidate}
            guard try store.snapshot()==previous else {throw BootRecoveryAssessmentError.changedRecord}
            return try Self(previous:previous,device:device,report:report)
        }
    }
}
enum BootRecoveryAssessmentError:Error {case invalidRecord,wrongCandidate,changedRecord}
