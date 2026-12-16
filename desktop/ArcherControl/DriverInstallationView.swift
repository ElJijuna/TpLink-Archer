import SwiftUI
import AppKit

struct DriverInstallationView:View {
    @ObservedObject var model:DriverInstallationModel
    @Environment(\.dismiss) private var dismiss
    var body:some View {
        VStack(alignment:.leading,spacing:20){
            Label("Controlador USB Archer",systemImage:"externaldrive.connected.to.line.below").font(.title2.bold())
            Text("Instala la extensión que permite a Archer Control acceder al adaptador USB.").foregroundStyle(.secondary)
            if model.checking{ProgressView("Comprobando firmas y perfiles…")}
            ScrollView{VStack(alignment:.leading,spacing:12){
                if model.report.ready{Label("Listo para solicitar activación a macOS",systemImage:"checkmark.seal").foregroundStyle(.green)}
                ForEach(Array(model.report.issues.enumerated()),id:\.offset){_,issue in Label(issue,systemImage:"info.circle").fixedSize(horizontal:false,vertical:true)}
                if !model.status.isEmpty{Divider();Text(model.status).textSelection(.enabled)}
            }.frame(maxWidth:.infinity,alignment:.leading)}
            HStack{
                Button("Ajustes del Sistema"){NSWorkspace.shared.open(URL(fileURLWithPath:"/System/Applications/System Settings.app"))}
                Spacer();Button("Comprobar"){model.refresh()}.disabled(model.busy || model.checking)
                Button("Activar controlador"){model.activate()}.buttonStyle(.borderedProminent).disabled(!model.report.ready || model.busy || model.checking)
                Button("Cerrar"){dismiss()}
            }
        }.padding(28).frame(width:650,height:420).onAppear{model.refresh()}
    }
}
