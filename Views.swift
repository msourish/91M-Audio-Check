import SwiftUI
import AppKit
import UniformTypeIdentifiers

extension Color {
    init(hex: Int) {
        self.init(.sRGB, red: Double((hex >> 16) & 255)/255, green: Double((hex >> 8) & 255)/255, blue: Double(hex & 255)/255)
    }
    static let canvas = Color(hex:0x111214)
    static let panel = Color(hex:0x1B1C1F)
    static let line = Color.white.opacity(0.09)
    static let gold = Color(hex:0xFFBC58)
    static let mintGreen = Color(hex:0x68D9AE)
    static let ink = Color(hex:0xF6F5F2)
    static let softer = Color(hex:0xAAAEB6)
    static let muted = Color(hex:0x9498A1)
}
private let brandImage: NSImage = {
    guard let src = Bundle.main.url(forResource:"Brand",withExtension:"png"),
          let image = NSImage(contentsOf:src), let bitmap = image.cgImage(forProposedRect:nil, context:nil, hints:nil),
          let mark = bitmap.cropping(to:CGRect(x:610,y:1231,width:1746,height:543)) else { return NSImage() }
    return NSImage(cgImage:mark,size:NSSize(width:1746,height:543))
}()
private struct Rule: View {
    var body: some View { Rectangle().fill(Color.line).frame(height:1) }
}
private struct ControlStyle: ButtonStyle {
    var primary = false
    var clear = false
    var compact = false
    @State private var over = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size:compact ? 12 : 13,weight:.semibold))
            .padding(.horizontal,compact ? 9 : 14)
            .frame(height:compact ? 28 : 35)
            .foregroundColor(primary ? Color(hex:0x251B0D) : clear && !over ? .softer : .ink)
            .background(RoundedRectangle(cornerRadius:compact ? 7 : 9,style:.continuous)
                .fill(primary ? (over ? Color(hex:0xFFCD80) : .gold) : .white.opacity(over ? 0.115 : clear ? 0 : 0.065)))
            .overlay(RoundedRectangle(cornerRadius:compact ? 7 : 9,style:.continuous)
                .stroke(.white.opacity(primary ? 0.16 : clear ? 0 : 0.085)))
            .contentShape(Rectangle())
            .opacity(enabled ? (configuration.isPressed ? 0.72 : 1) : 0.44)
            .onHover { over = $0 }
    }
}
private struct SmallLabel: View {
    let value: String
    init(_ value: String) { self.value = value }
    var body: some View {
        Text(value == "Peak dBFS" ? "PEAK dBFS" : value.uppercased()).font(.system(size:10.5,weight:.semibold)).tracking(1.05).foregroundColor(.muted).lineLimit(1)
    }
}
private struct Status: View {
    let report: Report
    var body: some View {
        let color: Color = report.needsAttention ? .gold : .mintGreen
        HStack(spacing:5) {
            Image(systemName:report.needsAttention ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
            Text(report.verdict)
        }.font(.system(size:12,weight:.medium)).foregroundColor(color)
        .padding(.horizontal,9).padding(.vertical,5).background(Capsule().fill(color.opacity(0.09)))
    }
}

// The idle artwork is ornamental. Result views draw the selected file's measured samples.
private struct SignalArt: View {
    var body: some View {
        Canvas { ctx, sz in
            let mid = sz.height/2, n = 85
            for j in 0..<n {
                let u = Double(j)/Double(n-1)
                let x = sz.width * u
                func swell(_ center: Double, _ radius: Double) -> Double {
                    exp(-pow((u-center)/radius,2))
                }
                let amp = 0.13*swell(0.17,0.06) + 0.55*swell(0.37,0.085) + 0.98*swell(0.56,0.068) + 0.43*swell(0.74,0.10) + 0.09*swell(0.88,0.05)
                let high = max(1.4, amp * mid * (0.35 + 0.67*abs(cos(77*u + sin(u*18)*2))))
                let color = Color(red:1,green:0.57+0.26*swell(0.57,0.25),blue:0.20+0.32*swell(0.57,0.21))
                let a = 0.20 + 0.79*swell(0.56,0.34)
                let bar = CGRect(x:x-1.25,y:mid-high,width:2.5,height:2*high)
                ctx.fill(Path(roundedRect:bar,cornerRadius:1.25),with:.color(color.opacity(a)))
            }
        }.accessibilityHidden(true)
    }
}
private struct MeasuredWave: View {
    let peaks: [Float]
    var body: some View {
        Canvas { ctx, sz in
            guard !peaks.isEmpty else { return }
            let step = sz.width/CGFloat(peaks.count)
            for i in peaks.indices {
                let v = CGFloat(peaks[i])
                let h = max(1.5,sz.height * sqrt(v))
                let rect = CGRect(x:step * CGFloat(i),y:(sz.height-h)/2,width:max(1,step*0.73),height:h)
                ctx.fill(Path(roundedRect:rect,cornerRadius:0.65),with:.color(v >= 1 ? Color(hex:0xFF735E) : .gold.opacity(0.50+0.50*Double(v))))
            }
        }.accessibilityLabel("Sample peak waveform")
    }
}

struct Dashboard: View {
    @ObservedObject var session: Session
    @State private var hovering = false
    private var indicator: Color {
        switch session.state { case .watching: return .mintGreen; case .starting: return .muted; default: return .gold }
    }
    private var title: some View {
        HStack(spacing:13) {
            Image(nsImage:brandImage).resizable().interpolation(.high).aspectRatio(contentMode:.fit).frame(width:60,height:20)
                .accessibilityLabel("91M")
            Rectangle().fill(Color.white.opacity(0.19)).frame(width:1,height:18)
            Text("Audio Check").font(.system(size:16,weight:.semibold)).tracking(-0.3)
            Spacer()
            HStack(spacing:7) {
                Circle().fill(session.busy ? .gold : indicator).frame(width:7,height:7)
                Text(session.busy ? "Checking" : session.state.rawValue)
                    .font(.system(size:12.5,weight:.medium))
            }.foregroundColor(.ink)
            let label = session.state == .paused ? "Resume" : session.state == .watching ? "Pause" : "Retry"
            Button(action:session.toggle) {
                Image(systemName: session.busy ? "waveform" : label == "Resume" ? "play.fill" : label == "Pause" ? "pause.fill" : "arrow.clockwise")
                    .font(.system(size:10,weight:.bold)).frame(width:12)
            }.buttonStyle(ControlStyle(compact:true)).help(label + " automatic checks")
            .accessibilityLabel(label + " automatic checks").disabled(session.busy || session.state == .starting)
        }
        .padding(.leading,87).padding(.trailing,24).frame(height:56)
    }
    var body: some View {
        VStack(spacing:0) {
            title
            Rule()
            if let message = session.notice {
                HStack(spacing:9) {
                    Image(systemName:"exclamationmark.circle").foregroundColor(.gold)
                    Text(message).font(.system(size:12.5,weight:.medium)).lineLimit(3)
                    Spacer()
                    if session.state == .offline || session.state == .error {
                        Button("Change folder") { session.choose(folderOnly:true) }.buttonStyle(ControlStyle(compact:true))
                    }
                    Button { session.notice = nil } label:{ Image(systemName:"xmark") }.buttonStyle(ControlStyle(clear:true,compact:true)).help("Dismiss")
                }.padding(.horizontal,24).padding(.vertical,8).background(Color.gold.opacity(0.085))
            }
            if let current = session.current, session.progress == nil {
                CheckDetails(session:session,check:current).id(current.id)
            } else {
                Home(session:session,hovering:hovering)
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.top)
        .foregroundColor(.ink).accentColor(.gold)
        .background(Color.canvas.ignoresSafeArea())
        .overlay {
            if hovering {
                ZStack {
                    RoundedRectangle(cornerRadius:14).fill(Color.canvas.opacity(0.97))
                    RoundedRectangle(cornerRadius:14).strokeBorder(Color.gold,style:StrokeStyle(lineWidth:2,dash:[8,5]))
                    VStack(spacing:15) {
                        Image(systemName:"arrow.down.to.line.compact").font(.system(size:32)).foregroundColor(.gold)
                        Text("Drop to check audio").font(.system(size:22,weight:.semibold))
                    }
                }.padding(10).allowsHitTesting(false)
            }
        }
        .onDrop(of:[UTType.fileURL],isTargeted:$hovering) { providers in
            guard providers.count == 1, let first = providers.first else { session.notice = "Drop one ZIP, stem folder or WAV at a time."; return false }
            first.loadDataRepresentation(forTypeIdentifier:UTType.fileURL.identifier) { data, _ in
                let url = data.flatMap { URL(dataRepresentation:$0,relativeTo:nil) }
                DispatchQueue.main.async {
                    if let url { session.inspect(url) } else { session.notice = "Choose a file or folder from Finder." }
                }
            }
            return true
        }
        .preferredColorScheme(.dark)
    }
}
private struct Home: View {
    @ObservedObject var session: Session
    let hovering: Bool
    var body: some View {
        VStack(alignment:.leading,spacing:0) {
            VStack(spacing:0) {
                ZStack(alignment:.leading) {
                    RadialGradient(colors:[Color(hex:0x47321D).opacity(0.48),Color.panel.opacity(0)],center:UnitPoint(x:0.78,y:0.45),startRadius:1,endRadius:240)
                    if let p = session.progress {
                        VStack(alignment:.leading,spacing:12) {
                            HStack {
                                Text(p.phase).font(.system(size:23,weight:.semibold))
                                Spacer()
                                if p.total > 0 { Text("\(min(p.done + 1,p.total)) / \(p.total)").font(.system(size:13,weight:.medium,design:.monospaced)).foregroundColor(.gold) }
                            }
                            Text(p.name).foregroundColor(.softer).lineLimit(1).truncationMode(.middle)
                            if p.total > 0 {
                                ProgressView(value:(p.metering ? 0.85 : 0.0) + (p.metering ? 0.15 : 0.85)*Double(p.done)/Double(max(1,p.total))).tint(.gold)
                            } else { ProgressView().progressViewStyle(.linear).tint(.gold) }
                        }.padding(26)
                    } else {
                        HStack(spacing:0) {
                            Spacer()
                            SignalArt().frame(maxWidth:340).frame(height:129)
                        }.padding(.trailing,19)
                        VStack(alignment:.leading,spacing:10) {
                            Text("Check an export").font(.system(size:26,weight:.semibold)).tracking(-0.7)
                            Text("Drop a Studio ZIP, stem folder or WAV here.").font(.system(size:13.5)).foregroundColor(.softer)
                            Button { session.choose(folderOnly:false) } label:{
                                HStack(spacing:7) { Image(systemName:"plus").font(.system(size:12,weight:.bold)); Text("Choose export…") }
                            }.buttonStyle(ControlStyle(primary:true)).padding(.top,10)
                                .keyboardShortcut("o",modifiers:.command)
                        }.padding(.leading,25)
                    }
                }.frame(height:166)
                Rule()
                HStack(spacing:12) {
                    Image(systemName:"folder").foregroundColor(.gold).font(.system(size:17))
                    Text("Watch folder").font(.system(size:12,weight:.medium)).foregroundColor(.softer)
                    Button { session.open(session.folder) } label: {
                        Text((session.folder.path as NSString).abbreviatingWithTildeInPath)
                           .lineLimit(1).truncationMode(.middle).font(.system(size:12.5,weight:.medium))
                    }.buttonStyle(.plain).help("Open \(session.folder.path)")
                    Spacer(minLength:5)
                    Button("Change…") { session.choose(folderOnly:true) }.buttonStyle(ControlStyle(compact:true)).disabled(session.busy)
                }.padding(.horizontal,21).frame(height:53).background(Color.black.opacity(0.08))
            }.background(Color.panel).clipShape(RoundedRectangle(cornerRadius:16,style:.continuous))
                .overlay(RoundedRectangle(cornerRadius:16,style:.continuous).stroke(Color.line))
            HStack {
                Text("Recent checks").font(.system(size:16,weight:.semibold)).tracking(-0.2)
                Spacer()
                Button {
                    session.openOutput()
                } label:{
                    HStack(spacing:6) { Text("Open Resolve folder"); Image(systemName:"arrow.up.right").font(.system(size:10,weight:.semibold)) }
                }.buttonStyle(ControlStyle(clear:true,compact:true))
            }.padding(.top,22).padding(.bottom,10)
            if session.history.isEmpty {
                VStack(spacing:9) {
                    Image(systemName:"waveform.path").font(.system(size:25,weight:.medium)).foregroundColor(.muted).padding(.bottom,3)
                    Text(session.busy ? "Checking your first export" : "No checks yet").font(.system(size:14,weight:.medium))
                    Text(session.busy ? "Your report will open automatically." : "Save a new multitrack in the watch folder to start automatically.")
                        .font(.system(size:12.5)).foregroundColor(.softer)
                }.frame(maxWidth:.infinity,maxHeight:.infinity)
                .overlay(RoundedRectangle(cornerRadius:12).stroke(.white.opacity(0.105),style:StrokeStyle(lineWidth:1,dash:[5,5])))
            } else {
                ScrollView {
                    LazyVStack(spacing:0) {
                        ForEach(session.history) { item in
                            CheckRow(session:session,record:item).disabled(session.busy)
                            if item.id != session.history.last?.id { Rule().padding(.leading,67) }
                        }
                    }
                }.background(Color.panel.opacity(0.65)).clipShape(RoundedRectangle(cornerRadius:13))
            }
            HStack(spacing:7) {
                Image(systemName:"lock").font(.system(size:11))
                Text("Local processing").font(.system(size:11.5))
                Spacer()
                if session.state == .paused && !session.manualRunning { Text("New exports wait until you resume.").foregroundColor(.gold) }
                else { Text("Originals preserved").font(.system(size:11.5)) }
            }.foregroundColor(.muted).padding(.top,16)
        }.padding(.horizontal,26).padding(.top,24).padding(.bottom,17)
    }
}
private struct CheckRow: View {
    @ObservedObject var session: Session
    let record: Check
    @State private var over = false
    var body: some View {
        let r = record.report
        Button {
            session.selected = record.id
        } label:{
            HStack(spacing:13) {
                Image(systemName:r.count > 1 ? "square.stack.3d.up" : "waveform")
                    .font(.system(size:17)).foregroundColor(.gold)
                    .frame(width:37,height:37).background(RoundedRectangle(cornerRadius:9).fill(Color.gold.opacity(0.08)))
                VStack(alignment:.leading,spacing:4) {
                    Text(r.displayName).font(.system(size:14,weight:.medium)).lineLimit(1).truncationMode(.middle)
                    Text(r.count == 0 ? "Check details" : r.fileSummary).foregroundColor(.softer).font(.system(size:12)).lineLimit(1)
                }
                Spacer(minLength:6)
                Text(record.date.formatted(date:.abbreviated,time:.shortened)).foregroundColor(.muted).font(.system(size:11.5))
                Status(report:r).frame(width:124,alignment:.trailing)
                Image(systemName:"chevron.right").font(.system(size:10,weight:.bold)).foregroundColor(.muted)
            }.padding(.horizontal,16).frame(height:66).contentShape(Rectangle())
            .background(over ? Color.white.opacity(0.05) : .clear)
        }.buttonStyle(.plain).onHover { over = $0 }
        .contextMenu {
            Button("Open report") { session.selected = record.id }
            if let src = r.original { Button("Recheck source") { session.inspect(src) } }
            if r.copied { Button("Open verified copies") { session.open(r.destination) } }
            if let source = r.original { Button("Show source") { session.open(source) } }
            Divider()
            Button("Remove from history") { session.remove(record.id) }
        }
    }
}

private struct CheckDetails: View {
    @ObservedObject var session: Session
    let check: Check
    @State private var index = 0
    @State private var hoverIndex: Int?
    @State private var metadataOpen = false
    private var r: Report { check.report }
    private var active: Stem? { r.entries.indices.contains(index) ? r.entries[index] : nil }
    private var subtitle: String {
        if r.review { return r.message }
        if r.single { return "Read-only scan   ·   Original file unchanged" }
        if r.reused == true { return "Existing copies match   ·   No duplicates created" }
        return "\(r.count) audio matches   ·   \(r.editorRemoved ?? 0) Studio notes removed   ·   \(r.labelsRemoved ?? 0) plain AI labels removed"
    }
    private var navigation: some View {
        HStack(spacing:7) {
            Button { session.selected = nil } label:{
                Label("Recent checks",systemImage:"chevron.left")
            }.buttonStyle(ControlStyle(clear:true,compact:true)).keyboardShortcut("[",modifiers:.command)
            Spacer()
            Button { session.choose(folderOnly:false) } label:{ Label("New check",systemImage:"plus") }
                .buttonStyle(ControlStyle(compact:true)).keyboardShortcut("o",modifiers:.command)
        }.padding(.horizontal,18).padding(.vertical,11)
    }
    private var heading: some View {
        VStack(alignment:.leading,spacing:7) {
            HStack(spacing:14) {
                Text(r.displayName).font(.system(size:22,weight:.semibold)).tracking(-0.5).lineLimit(1).truncationMode(.middle).help(r.title)
                Status(report:r)
                Spacer()
                if r.count > 0 { Text(r.fileSummary).font(.system(size:12)).foregroundColor(.softer).lineLimit(1).layoutPriority(1) }
            }
            Text(subtitle).font(.system(size:12.5)).lineLimit(3).help(subtitle).foregroundColor(r.review ? .gold : .softer).textSelection(.enabled)
            if !r.review && !r.meterWarnings.isEmpty {
                Text(r.meterWarnings.joined(separator:" ")).font(.system(size:12)).foregroundColor(.gold).lineLimit(2).help(r.meterWarnings.joined(separator:"\n"))
            }
        }
    }
    private func inspector(_ item: Stem) -> some View {
        VStack(alignment:.leading,spacing:9) {
            HStack(spacing:10) {
                Image(systemName:"waveform").foregroundColor(.gold)
                Text(item.name).font(.system(size:13,weight:.semibold)).lineLimit(1).truncationMode(.middle)
                Spacer()
                if item.sampleRate != nil {
                    Text(item.layout).foregroundColor(.softer)
                    Text(item.duration).monospacedDigit().foregroundColor(.softer)
                    Rectangle().fill(Color.line).frame(width:1,height:14)
                    Text("Sample peak").foregroundColor(.softer)
                    Text(peakLabel(item.measurements) + " dBFS").fontWeight(.medium).monospacedDigit().foregroundColor(item.flag == nil ? .ink : .gold)
                }
            }.font(.system(size:12))
            if let data = item.measurements {
                MeasuredWave(peaks:data.waveform).frame(height:53)
                    .help("Measured sample peaks over time. Full-scale values are marked in red.")
            } else {
                Text(item.notes.isEmpty ? "No waveform available for this file." : item.notes.joined(separator:" ")).foregroundColor(.softer).font(.system(size:12.5)).lineLimit(3)
            }
        }.padding(.horizontal,17).padding(.vertical,15)
            .background(RoundedRectangle(cornerRadius:12,style:.continuous).fill(Color.panel))
            .overlay(RoundedRectangle(cornerRadius:12,style:.continuous).stroke(Color.line))
    }
    private var listHeader: some View {
        HStack(spacing:12) {
            SmallLabel("File").frame(maxWidth:.infinity,alignment:.leading)
            SmallLabel("Rate").frame(width:72,alignment:.trailing)
            SmallLabel("Format").frame(width:98,alignment:.trailing)
            SmallLabel("Length").frame(width:86,alignment:.trailing)
            SmallLabel("Peak dBFS").frame(width:86,alignment:.trailing)
            SmallLabel("Status").frame(width:90,alignment:.trailing)
        }.padding(.horizontal,14).frame(height:35)
    }
    private func row(_ i: Int) -> some View {
        let e = r.entries[i]
        let active = index == i
        let warning = r.review || e.flag != nil
        return Button { index = i } label: {
            HStack(spacing:12) {
                Text(e.name).fontWeight(active ? .semibold : .regular).lineLimit(1).truncationMode(.middle)
                    .foregroundColor(active ? .gold : .ink).frame(maxWidth:.infinity,alignment:.leading)
                Text(e.rate).frame(width:72,alignment:.trailing)
                Text(e.depth).frame(width:98,alignment:.trailing)
                Text(e.duration).monospacedDigit().frame(width:86,alignment:.trailing)
                Text(peakLabel(e.measurements)).monospacedDigit().frame(width:86,alignment:.trailing)
                HStack(spacing:5) {
                    Image(systemName:warning ? "exclamationmark.circle" : "checkmark")
                    Text(r.review ? "Review" : e.flag ?? (r.copied ? "Match" : "Checked"))
                }.foregroundColor(warning ? .gold : .mintGreen).font(.system(size:11.5,weight:.medium))
                    .lineLimit(1).minimumScaleFactor(0.76).frame(width:90,alignment:.trailing)
            }
            .font(.system(size:12.5)).foregroundColor(.softer)
            .padding(.horizontal,14).frame(height:35).contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius:7).fill(active ? Color.gold.opacity(0.105) : .white.opacity(hoverIndex == i ? 0.06 : 0)))
        }.buttonStyle(.plain).onHover { inside in hoverIndex = inside ? i : nil }
            .help(e.name + (e.flag.map { "   ·   " + $0 } ?? ""))
    }
    private var metadata: some View {
        VStack(alignment:.leading,spacing:12) {
            Text("Source details").font(.system(size:15,weight:.semibold))
            Text(r.message).fixedSize(horizontal:false,vertical:true).font(.system(size:13))
            Text("Studio notes   \(r.studioCount)    ·    Possible AI labels   \(r.markerCount)    ·    C2PA   \(r.credentialCount)").font(.system(size:12)).foregroundColor(.softer)
            if let stem = active {
                Divider()
                Text(stem.name).fontWeight(.medium)
                if let hash = stem.sha256 {
                    SmallLabel("Audio SHA-256")
                    Text(hash).font(.system(size:11.5,design:.monospaced)).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                }
                if let m = stem.measurements {
                    Text("At or above full scale   \(m.clippedSamples)     ·     Non-finite   \(m.invalidSamples)").font(.system(size:12)).foregroundColor(.softer)
                }
                if !stem.notes.isEmpty { Text(stem.notes.joined(separator:"\n")).font(.system(size:12.5)).fixedSize(horizontal:false,vertical:true) }
            }
            Text("Metadata alone cannot establish authorship. Audio watermarks and signature validity are outside this check.").foregroundColor(.softer).font(.system(size:11.5)).fixedSize(horizontal:false,vertical:true)
        }.frame(width:360,alignment:.leading).padding(18)
    }
    private var footer: some View {
        HStack(spacing:8) {
            Button { metadataOpen.toggle() } label:{ Label("Details",systemImage:"info.circle") }
                .buttonStyle(ControlStyle(clear:true)).popover(isPresented:$metadataOpen,arrowEdge:.top) { metadata }
            Button { session.copyReport(check) } label: { Label(session.copied ? "Copied" : "Copy report", systemImage:session.copied ? "checkmark" : "doc.on.doc") }
                .buttonStyle(ControlStyle(clear:true))
            Button { session.export(check) } label: { Label("Save report…",systemImage:"square.and.arrow.up") }
                .buttonStyle(ControlStyle(clear:true)).keyboardShortcut("s",modifiers:.command)
            Spacer(minLength:6)
            if let src = r.original {
                Button("Show source") { session.open(src) }.buttonStyle(ControlStyle())
            }
            if let out = r.destination {
                Button { session.open(out) } label:{ Label("Open copies",systemImage:"folder") }.buttonStyle(ControlStyle(primary:true))
            } else if let src = r.original {
                Button { session.inspect(src) } label:{ Label("Recheck",systemImage:"arrow.clockwise") }.buttonStyle(ControlStyle(primary:true))
            }
        }.padding(.horizontal,18).padding(.vertical,15)
    }
    var body: some View {
        VStack(alignment:.leading,spacing:0) {
            navigation
            VStack(alignment:.leading,spacing:0) {
                heading.padding(.bottom,16)
                if let e = active {
                    inspector(e)
                    listHeader.padding(.top,9)
                    Rule()
                    ScrollView {
                        LazyVStack(spacing:0) {
                            ForEach(r.entries.indices,id:\.self) { i in row(i) }
                        }.padding(.vertical,5)
                    }.frame(maxWidth:.infinity,maxHeight:.infinity)
                } else {
                    VStack(spacing:12) {
                        Image(systemName:"doc.badge.ellipsis").font(.system(size:31)).foregroundColor(.gold)
                        Text("No copies created").font(.headline)
                        Text("Check the source, then choose Recheck.").foregroundColor(.softer)
                    }.frame(maxWidth:.infinity,maxHeight:.infinity)
                }
            }.padding(.horizontal,26)
            Rule()
            footer
        }
    }
}
