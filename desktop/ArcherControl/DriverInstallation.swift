import Foundation
import Combine
import SystemExtensions

// SystemExtensions is the authority for installation. No boot/recovery gates or
// packet operations are enabled by a successful activation request.
enum DriverActivationEvent {case approval,reboot,completed,failed(String)}
protocol DriverActivationSubmitting:AnyObject {func activate(_ event:@escaping(DriverActivationEvent)->Void)}
final class SystemDriverActivator:NSObject,DriverActivationSubmitting,OSSystemExtensionRequestDelegate {
    private var pending:OSSystemExtensionRequest?,event:((DriverActivationEvent)->Void)?
    private var replacementDenied=false
    func activate(_ event:@escaping(DriverActivationEvent)->Void){
        precondition(Thread.isMainThread);guard pending==nil else{event(.failed("Ya hay una solicitud de activación en curso."));return}
        let request=OSSystemExtensionRequest.activationRequest(forExtensionWithIdentifier:DriverInstallPolicy.driverID,queue:.main)
        pending=request;self.event=event;replacementDenied=false;request.delegate=self
        OSSystemExtensionManager.shared.submitRequest(request)
    }
    func requestNeedsUserApproval(_ request:OSSystemExtensionRequest){guard pending === request else{return};event?(.approval)}
    func request(_ request:OSSystemExtensionRequest,actionForReplacingExtension existing:OSSystemExtensionProperties,withExtension ext:OSSystemExtensionProperties)->OSSystemExtensionRequest.ReplacementAction {
        guard pending === request else{return .cancel};replacementDenied=true;return .cancel
    }
    func request(_ request:OSSystemExtensionRequest,didFinishWithResult result:OSSystemExtensionRequest.Result){
        guard pending === request else{return};let callback=event;pending=nil;event=nil
        switch result {case .completed:callback?(.completed);case .willCompleteAfterReboot:callback?(.reboot);@unknown default:callback?(.failed("macOS devolvió un resultado de activación desconocido."))}
    }
    func request(_ request:OSSystemExtensionRequest,didFailWithError error:Error){
        guard pending === request else{return};let callback=event;pending=nil;event=nil
        let ns=error as NSError
        callback?(.failed(replacementDenied ? "Ya hay otra versión instalada. Revisa el reemplazo antes de actualizar.":"\(error.localizedDescription) (\(ns.domain):\(ns.code))"))
    }
}
final class DriverInstallationModel:ObservableObject {
    @Published private(set) var report=DriverInstallReport(issues:["Comprobando los archivos de instalación…"])
    @Published private(set) var checking=false
    @Published private(set) var busy=false
    @Published var presented=false
    @Published private(set) var status=""
    private var requestToken:UUID?
    private let app:URL,activator:DriverActivationSubmitting,inspect:(URL)->DriverInstallReport
    init(app:URL=Bundle.main.bundleURL,activator:DriverActivationSubmitting=SystemDriverActivator(),inspect:@escaping(URL)->DriverInstallReport={DriverInstallPolicy.inspect(app:$0)}){self.app=app;self.activator=activator;self.inspect=inspect}
    func refresh(){check(thenActivate:false)}
    func activate(){check(thenActivate:true)}
    private func check(thenActivate:Bool){
        precondition(Thread.isMainThread);guard !busy && !checking else{return};checking=true
        let url=app,inspect=self.inspect
        DispatchQueue.global(qos:.userInitiated).async{[weak self] in
            let result=inspect(url)
            DispatchQueue.main.async{[weak self] in
                guard let self=self else{return};self.report=result;self.checking=false
                guard thenActivate else{return}
                guard result.ready else{self.status="Completa los requisitos de instalación indicados.";return}
                self.busy=true;self.status="Solicitando activación a macOS…"
                let token=UUID();self.requestToken=token
                self.activator.activate{[weak self] value in self?.receive(value,token:token)}
            }
        }
    }
    private func receive(_ event:DriverActivationEvent,token:UUID){
        precondition(Thread.isMainThread);guard busy,requestToken==token else{return}
        switch event {
        case .approval:status="macOS necesita tu aprobación. Revisa Ajustes del Sistema para permitir la extensión."
        case .reboot:busy=false;requestToken=nil;status="macOS completará la activación después de reiniciar."
        case .completed:busy=false;requestToken=nil;status="macOS completó la activación de la extensión. La interfaz de red sigue en desarrollo."
        case .failed(let message):busy=false;requestToken=nil;status=message
        }
    }
}
