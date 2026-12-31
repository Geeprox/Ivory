import SwiftUI

struct ScoreFinder:View {
    typealias Scope=PerformanceLibrary.Scope
    private struct Scan:Equatable {
        let revision:Int
        let recordings:Bool
    }
    @Bindable var lesson:Lesson
    @State private var library:PerformanceLibrary?
    @State private var expanded=Set<String>()
    @State private var showCatalog=false
    @State private var downloadedOnly=false
    @State private var online=[HostedScore]()
    @State private var nextPage:Int?=0
    @State private var searching=false
    @State private var pending:PerformanceItem?
    @State private var progress=0
    @State private var request=0
    @State private var task:Task<Void,Never>?
    @State private var error:String?
    @State private var refresh=0
    @State private var scoresReady:Int?
    @State private var recordingsReady:Int?
    @State private var dropping=false
    @State private var practiceAfterDrop:(query:String,id:String,revision:Int)?
    @FocusState private var typing:Bool

    private var query:String {lesson.scoreQuery.trimmingCharacters(in:.whitespacesAndNewlines)}
    private var scope:Scope {lesson.scoreScope.resolved(for:query)}
    private var scanningSongs:Bool {scope.needsRecordings && recordingsReady != refresh}

    private func cancel() {
        request+=1
        task?.cancel()
        task=nil;pending=nil;progress=0;searching=false
    }
    private func resetResults() {
        cancel()
        online=[];nextPage=0
        error=nil;expanded=[];showCatalog=false
    }
    private func lookup() {
        guard let offset=nextPage,!query.isEmpty else {return}
        cancel()
        let term=query,current=request
        searching=true;error=nil
        task=Task { @MainActor in
            do {
                let page=try await MutopiaSearch.lookup(term,offset:offset)
                guard !Task.isCancelled,current==request,query==term else {return}
                var ids=Set(online.map(\.id))
                online+=page.results.filter{ids.insert($0.id).inserted}
                nextPage=page.next
            } catch {
                guard !Task.isCancelled,current==request else {return}
                self.error="Mutopia 暂时无法连接，可重试或打开已下载的谱。"
            }
            searching=false;task=nil
        }
    }
    private func sync(_ wanted:PopScore) {
        guard let library,!library.cloudArchives.isEmpty,!searching,pending==nil else {return}
        cancel()
        let selection=query,current=request
        searching=true;error=nil
        task=Task { @MainActor in
            do {
                try await library.prepareCollection(wanted.id)
                guard !Task.isCancelled,current==request,lesson.findingScore,query==selection else {return}
                task=nil;searching=false
                refresh+=1
                practiceAfterDrop=(selection,wanted.id,refresh)
            } catch {
                guard !Task.isCancelled,current==request else {return}
                task=nil;searching=false;self.error=error.localizedDescription
            }
        }
    }
    private func close() {
        cancel()
        lesson.findingScore=false
    }
    private func scan()async {
        let revision=refresh
        if library==nil {
            let cached=await PerformanceLibrary.initialIndex()
            guard !Task.isCancelled,refresh==revision else {return}
            library=cached
        }
        if scoresReady != revision {
            let complete=library?.embeddedCount==PopScore.all.count && !PopScore.all.isEmpty
            let scores=await PerformanceLibrary.current(source:lesson.scoreSource,recent:lesson.recent,
                                                        linked:lesson.scoreLinks,fullBank:complete)
            guard !Task.isCancelled,refresh==revision else {return}
            library=scores
            scoresReady=revision
            if let selection=practiceAfterDrop,selection.revision==revision {
                practiceAfterDrop=nil
                let resolved=scores.search("#"+selection.id,in:.pop)
                if lesson.findingScore,selection.query==query,
                   let item=resolved.returnItem ?? resolved.otherScore {
                    open(item)
                    return
                }
            }
        }
        guard scanningSongs,let scores=library else {return}
        let combined=await scores.includingRecordings(linked:lesson.scoreLinks,household:lesson.scoreHousehold)
        guard !Task.isCancelled,refresh==revision else {return}
        library=combined
        recordingsReady=revision
    }
    private func open(_ item:PerformanceItem,demo:Bool=false) {
        cancel()
        pending=item;error=nil
        let current=request
        let practice = !demo && (item.practiceEntry || scope == .pop || lesson.book.entry(for:item.id) != nil)
        task=Task { @MainActor in
            do {
                let score=try await item.read { portion in
                    Task { @MainActor in
                        if request==current,pending?.id==item.id {progress=max(progress,Int(portion*100))}
                    }
                }
                guard !Task.isCancelled,current==request,lesson.findingScore else {return}
                pending=nil;task=nil
                lesson.load(score,start:practice ? .practice:.demonstration,from:item.id)
            } catch {
                guard !Task.isCancelled,current==request,lesson.findingScore else {return}
                pending=nil;task=nil
                self.error="《"+item.title+"》暂时无法演奏。"+error.localizedDescription
            }
        }
    }

    private var header:some View {
        HStack(spacing:12) {
            Text("找歌曲与乐谱").font(.system(size:23,weight:.semibold,design:.serif))
            if let library {
                Group {
                    switch scope {
                    case .pop where library.embeddedCount==PopScore.all.count && library.embeddedCount>0:
                        Text("内置 \(library.embeddedCount) 首")
                    case .pop where scoresReady==refresh:
                        Text("\(library.pop.count) / \(PopScore.all.count) 首可练")
                    case .songs where !scanningSongs:Text("本机 \(library.songCount) 首歌曲")
                    case .all where scanningSongs:ProgressView().controlSize(.small).help("正在整理本机歌曲")
                    case .classic:Text("\(library.onlineCount) 份已索引")
                    default:EmptyView()
                    }
                }.font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
            Spacer()
            if scope == .classic,let library,library.offlineCount>0 {
                Button {
                    resetResults();downloadedOnly.toggle()
                } label:{
                    Label("离线可用 \(library.offlineCount)",systemImage:downloadedOnly ? "checkmark.circle.fill":"arrow.down.circle")
                        .foregroundStyle(downloadedOnly ? Color.champagne:Color.secondary)
                }.buttonStyle(.plain).help(downloadedOnly ? "显示全部古典谱":"只看离线可用的乐谱")
                .accessibilityValue(downloadedOnly ? "已选择":"未选择")
            }
            if scope.needsRecordings && (lesson.scoreHousehold || FileManager.default.fileExists(atPath:SongRecording.jobs.path)) {
                Toggle("家庭 KTV",isOn:$lesson.scoreHousehold).controlSize(.small)
            }
            if !lesson.scoreLinks.isEmpty {
                Menu("取消关联") {
                    ForEach(lesson.scoreLinks,id:\.path) {url in
                        Button((url.path as NSString).abbreviatingWithTildeInPath) {
                            if lesson.setScoreLinks(lesson.scoreLinks.filter{$0.path != url.path}) {
                                cancel();refresh+=1
                            } else {error="无法保存谱库位置，原有关联已保留。"}
                        }
                    }
                }.menuStyle(.borderlessButton).fixedSize()
            }
            Button{resetResults();refresh+=1}label:{Image(systemName:"arrow.clockwise")}
                .buttonStyle(.plain).help("刷新曲库").accessibilityLabel("刷新曲库")
            CloseSheet{close()}
        }
    }

    private func searchBar(_ results:PerformanceLibrary.Results)->some View {
        HStack(spacing:10) {
            Image(systemName:"magnifyingglass").foregroundStyle(Color.champagne)
            TextField(scope == .pop ? "歌名、歌手、拼音或编号":"曲名、作者、拼音或作品号",text:$lesson.scoreQuery)
                .textFieldStyle(.plain).font(.system(size:15)).focused($typing)
                .onSubmit {
                    guard pending==nil,!searching,library != nil else {return}
                    if let item=results.returnItem {open(item)}
                    else if scoresReady==refresh,let missing=results.missing,results.otherScore==nil {sync(missing)}
                }
            if !lesson.scoreQuery.isEmpty {
                Button{lesson.scoreQuery="";typing=true}label:{
                    Image(systemName:"xmark.circle.fill").foregroundStyle(.secondary)
                }.buttonStyle(.plain).accessibilityLabel("清空搜索")
            }
            if !query.isEmpty && (scope == .classic || scope == .personal) && !downloadedOnly && pending==nil {
                Divider().frame(height:17)
                if searching {
                    ProgressView().controlSize(.small)
                    Button("取消"){cancel()}.buttonStyle(.plain)
                } else if let page=nextPage {
                    Button(action:lookup) {
                        Label(page==0 ? "联网查找":"继续查找",systemImage:"globe")
                            .foregroundStyle(Color.champagne)
                    }.buttonStyle(.plain).disabled(library==nil || query.count>120)
                        .help("将当前搜索词发送给 Mutopia，查找更多公版钢琴谱")
                } else {
                    Text(online.isEmpty ? "未找到更多公版谱":"Mutopia · \(online.count) 份").foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal,13).frame(height:42)
        .background(.white.opacity(0.065),in:RoundedRectangle(cornerRadius:10))
        .overlay(RoundedRectangle(cornerRadius:10).strokeBorder(Color.champagne.opacity(typing ? 0.42:0.08)))
    }

    private func row(_ item:PerformanceItem,alternate:Bool=false,comparing:Bool=false)->some View {
        let entry=lesson.book.entry(for:item.id)
        let now=Date()
        let saved=entry?.next(at:now)
        let backing=saved?.goal==nil ? lesson.notebook.due(entry?.key,at:now):nil
        let bass=lesson.technique.beginner && saved?.goal==nil ? entry?.bass:nil
        let practice=item.practiceEntry || scope == .pop || saved != nil
        let action=backing != nil ? "复测伴奏":saved == nil ? "练习":saved?.goal?.recall != nil ? "复测":saved?.goal?.issue != nil ? "练难点":"继续"
        let path=saved?.goal==nil ? entry?.journey:nil
        let recap=path.flatMap{p in p.pending.map{scope in
            scope == .whole && p.completed != nil && p.speed>=1 ? "已完成原速背奏":scope.title+String(format:" · %g×",p.speed)
        }}
        let progress=backing?.task.title ?? bass.map{$0.title+" · 低音练习"} ?? recap
        let detail=progress ?? saved?.position.title ?? item.subtitle(comparing:comparing || alternate)
        let playLabel=item.needsDownload ? "下载并演奏":item.downloaded != nil ? "离线演奏":item.needsAnalysis ? "本机转谱并演奏":"演奏"
        let spoken=(practice ? action:playLabel)+item.title+"，"+detail
        let hint:String
        if practice {hint=saved == nil ? "进入逐句练习，等你弹对再继续":action+" · "+detail}
        else if item.needsDownload {hint="下载并演奏，保存到本机"}
        else if item.downloaded != nil {hint="已下载，可离线演奏"}
        else if item.needsAnalysis {hint="在本机估算双手钢琴谱，完成后自动演奏。下次可直接播放。"}
        else {hint="在琴台演奏《"+item.title+"》"}
        return HStack(spacing:9) {
            Button {open(item)} label:{
                HStack(spacing:13) {
                    ZStack {
                        RoundedRectangle(cornerRadius:9)
                            .fill(Color.champagne.opacity(alternate ? 0.04:0.09))
                        Image(systemName:item.downloaded != nil ? "checkmark.circle":item.icon)
                            .font(.system(size:15)).foregroundStyle(Color.champagne)
                    }.frame(width:36,height:36)
                    VStack(alignment:.leading,spacing:4) {
                        Text(item.title).font(.system(size:15,weight:.medium)).lineLimit(1)
                        Text(detail).font(.system(size:12)).foregroundStyle(.secondary).lineLimit(1)
                    }.help(item.title+" · "+item.subtitle)
                    Spacer(minLength:8)
                    rowAction(item,practice:practice ? action:nil)
                }
                .padding(.vertical,9).padding(.leading,alternate ? 28:0).padding(.trailing,5)
                .contentShape(Rectangle())
            }.buttonStyle(.plain)
                .accessibilityLabel(spoken).help(hint)
                .disabled(pending?.id==item.id)
                .contextMenu {
                    if let file=item.downloaded {
                        Button("在访达中显示"){NSWorkspace.shared.activateFileViewerSelecting([file])}
                    }
                }
            if practice {
                Button {open(item,demo:true)} label:{
                    Image(systemName:"play.fill").font(.system(size:11,weight:.semibold))
                        .foregroundStyle(Color.champagne).frame(width:29,height:29)
                        .background(Color.champagne.opacity(0.1),in:Circle())
                }.buttonStyle(.plain).help("听整曲示范").accessibilityLabel("听示范，"+item.title+"，"+detail)
                    .disabled(pending?.id==item.id).padding(.trailing,5)
            }
        }
    }

    @ViewBuilder private func rowAction(_ item:PerformanceItem,practice:String?)->some View {
        if pending?.id==item.id {
            ProgressView().controlSize(.small)
        } else if let practice {
            Text(practice).font(.system(size:12,weight:.semibold))
                .foregroundStyle(.black.opacity(0.88))
                .padding(.horizontal,13).frame(height:28).background(Color.champagne,in:Capsule())
        } else {
            if item.needsAnalysis {
                Text("转谱演奏").font(.system(size:12,weight:.medium)).foregroundStyle(Color.champagne)
            }
            Image(systemName:item.needsDownload ? "arrow.down.to.line":"play.fill")
                .font(.system(size:item.needsDownload ? 13:11,weight:.semibold))
                .foregroundStyle(.black.opacity(0.86))
                .frame(width:29,height:29).background(Color.champagne,in:Circle())
        }
    }
    private func group(_ group:PerformanceLibrary.Group)->some View {
        let open=expanded.contains(group.id)
        return VStack(alignment:.leading,spacing:0) {
            HStack(spacing:9) {
                row(group.first,comparing:open)
                if !group.others.isEmpty {
                    Button {
                        if open {expanded.remove(group.id)} else {expanded.insert(group.id)}
                    }label:{
                        HStack(spacing:5) {
                            Text(open ? "收起":"其他版本")
                            Image(systemName:open ? "chevron.up":"chevron.down").font(.system(size:9))
                        }.font(.system(size:12)).foregroundStyle(.secondary)
                        .padding(.vertical,7).padding(.horizontal,9)
                        .background(.white.opacity(0.055),in:Capsule())
                    }.buttonStyle(.plain)
                        .accessibilityLabel((open ? "收起":"展开")+group.first.title+"的其他版本")
                }
            }
            if open {ForEach(group.others){row($0,alternate:true)}}
            Divider().opacity(0.5)
        }
    }

    @ViewBuilder private func catalog(_ items:[PopScore],canCollapse:Bool)->some View {
        let label="仅有曲目信息 · \(items.count) 首"
        if canCollapse {
            Button {showCatalog.toggle()} label:{
                HStack {
                    Text(label)
                    Image(systemName:showCatalog ? "chevron.up":"chevron.down").font(.system(size:10))
                }.padding(.vertical,11).contentShape(Rectangle())
            }.buttonStyle(.plain).foregroundStyle(.secondary)
        } else {
            Text(label).foregroundStyle(.secondary).padding(.vertical,8)
        }
        if showCatalog || !canCollapse {
            ForEach(items){item in
                HStack(spacing:12) {
                    Text(item.id).monospacedDigit().foregroundStyle(.secondary).frame(width:36)
                    Text(item.title).lineLimit(1)
                    Spacer()
                    Text(item.artist).lineLimit(1).foregroundStyle(.secondary)
                }.font(.system(size:13)).padding(.vertical,7).padding(.trailing,5)
                .accessibilityElement(children:.combine)
            }
        }
    }

    private func empty(_ results:PerformanceLibrary.Results)->some View {
        VStack(spacing:10) {
            Image(systemName:"music.note.list").font(.system(size:26)).foregroundStyle(Color.champagne)
            if scope == .classic && downloadedOnly {
                Text("离线谱中没有匹配项").font(.headline)
                Button("查看古典谱"){downloadedOnly=false}
            } else if let other=results.otherScore,let wanted=results.missing {
                Text("POP909 #"+wanted.id+" 暂无分轨谱").font(.headline)
                Text("本机有同名乐谱，可直接演奏").foregroundStyle(.secondary)
                row(other).frame(maxWidth:420)
            } else if let item=results.missing,scope == .pop || scope == .personal {
                Text("《"+item.title+"》").font(.headline)
                Text("POP909 #"+item.id+" · "+item.artist).foregroundStyle(.secondary)
                if library?.cloudArchives.isEmpty==false {
                    if searching {
                        ProgressView("正在同步个人谱库")
                        Button("取消"){cancel()}
                    } else {
                        Button("从 iCloud 同步谱库并练习"){sync(item)}.buttonStyle(.borderedProminent)
                    }
                } else {
                    Text("个人谱库中缺少 "+item.id+".mid，可拖入同名钢琴谱或谱库").foregroundStyle(.secondary)
                }
            } else if (scope == .pop || scope == .personal), !query.isEmpty,
               let match=library?.search(query,in:.songs).returnItem {
                Text("《"+match.title+"》"+(scope == .pop ? "暂无 POP909 分轨谱":"暂无现成谱")).font(.headline)
                Button(match.estimated ? "查看音频估谱":"查看歌曲版本"){lesson.scoreScope = .songs}
            } else if let item=results.missing {
                Text("《"+item.title+"》还没有可演奏的乐谱").font(.headline)
                Text("POP909 #"+item.id+" · "+item.artist+"    目前只有曲目信息").foregroundStyle(.secondary)
                Text("把含有这首分轨谱的文件夹或 ZIP 拖到这里，即可关联整套谱库。").foregroundStyle(.secondary)
            } else if scope == .songs {
                Text(query.isEmpty ? "还没有本机歌曲":"没找到匹配的本机歌曲").font(.headline)
                Text("将含有 MP3、FLAC 或 M4A 的音乐目录拖到这里").foregroundStyle(.secondary)
            } else {
                Text("没有找到可演奏的乐谱").font(.headline)
                Text("试试歌手、拼音或作品号，也可拖入本机音乐目录").foregroundStyle(.secondary)
            }
            if scope != .all && !downloadedOnly && !(scope == .pop && results.missing != nil) {
                Button("搜索全部谱库"){lesson.scoreScope = .all}.buttonStyle(.link)
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
    }

    private var results:PerformanceLibrary.Results {
        var result=library?.search(query,in:scope,downloadedOnly:scope == .classic && downloadedOnly,
                                   online:online) ?? PerformanceLibrary.Results()
        if query.isEmpty {result.prioritize(lesson.book,backing:lesson.notebook)}
        return result
    }
    var body:some View {
        let matches=results
        VStack(alignment:.leading,spacing:14) {
            header
            searchBar(matches)
            Picker("谱库",selection:$lesson.scoreScope) {
                ForEach(Scope.allCases,id:\.self){value in
                    Text(value.rawValue).tag(value)
                }
            }.pickerStyle(.segmented).labelsHidden()
            if let pending {
                VStack(spacing:8) {
                    HStack {
                        Text((pending.needsDownload ? "正在下载 · ":pending.needsAnalysis ? "本机转谱 · ":"正在准备 · ")+pending.title).lineLimit(1)
                        Spacer()
                        if pending.needsAnalysis {
                            Text("完成后自动演奏   \(progress)%").monospacedDigit().foregroundStyle(.secondary)
                        }
                        Button("取消"){cancel()}
                    }
                    if pending.needsAnalysis {ProgressView(value:Double(progress),total:100)}
                }.font(.callout)
            } else if let issue=error ?? (scope.needsRecordings && !scanningSongs ? library?.collectionIssue:nil) {
                Text(issue).foregroundStyle(Color.champagne).font(.callout).lineLimit(2)
            }
            if scope == .songs && scanningSongs {
                ProgressView("正在整理歌曲…").controlSize(.small).frame(maxWidth:.infinity,maxHeight:.infinity)
            } else if library==nil || (scoresReady != refresh && scope != .classic && matches.groups.isEmpty) {
                ProgressView("正在整理乐谱…").controlSize(.small).frame(maxWidth:.infinity,maxHeight:.infinity)
            } else if matches.groups.isEmpty && matches.catalogOnly.count<=1 {
                empty(matches)
            } else {
                ScrollView {
                    LazyVStack(alignment:.leading,spacing:0){
                        if let other=matches.otherScore {
                            Text("暂无 POP909 分轨谱 · 以下是本机同名乐谱").foregroundStyle(.secondary)
                            row(other)
                            Divider()
                            Text("相关曲目").font(.callout).foregroundStyle(.secondary).padding(.top,8)
                        } else if let wanted=matches.missing,!matches.groups.isEmpty {
                            Text("《"+wanted.title+"》暂无可演奏版本，下方为相关曲目。")
                                .font(.callout).foregroundStyle(.secondary).padding(.bottom,6)
                        }
                        ForEach(matches.groups){group($0)}
                        if scoresReady==refresh && !matches.catalogOnly.isEmpty {
                            catalog(matches.catalogOnly,canCollapse:!matches.groups.isEmpty)
                        }
                    }.padding(.trailing,9)
                }.id(scope.rawValue+query+String(downloadedOnly)+String(online.count))
            }
            Divider()
            HStack {
                if !matches.groups.isEmpty || (scope == .pop && scoresReady==refresh) {
                    Text(scope == .pop ? "\(matches.groups.count) 首有谱":"\(matches.groups.count) 首").monospacedDigit()
                    if scope == .pop && scoresReady==refresh && !matches.catalogOnly.isEmpty {
                        Text("·  \(matches.catalogOnly.count) 首仅有目录").monospacedDigit()
                    }
                    if !searching,let item=matches.returnItem {Text(item.practiceEntry || lesson.book.entry(for:item.id) != nil ? "·  回车练习":item.needsDownload ? "·  回车下载并演奏":"·  回车演奏第一首")}
                }
                Spacer()
                switch scope {
                case .personal,.classic:
                    if matches.returnItem?.needsDownload != true && matches.groups.contains(where:{$0.first.needsDownload}) {
                        Label("下载并演奏",systemImage:"arrow.down.to.line")
                    }
                case .pop:
                    if scoresReady==refresh && library?.pop.count != PopScore.all.count {
                        Label("拖入谱库或 ZIP",systemImage:"tray.and.arrow.down")
                    }
                default:Label("可拖入乐谱文件夹或 ZIP",systemImage:"tray.and.arrow.down")
                }
            }.font(.system(size:12)).foregroundStyle(.secondary)
        }
        .padding(24).frame(width:658,height:544)
        .foregroundStyle(Color.milk).tint(.champagne)
        .overlay(RoundedRectangle(cornerRadius:13).strokeBorder(Color.champagne.opacity(dropping ? 0.9:0),lineWidth:2))
        .dropDestination(for:URL.self) { urls,_ in
            let wanted=matches.missing
            guard lesson.dropScores(urls) else {return false}
            resetResults();refresh+=1
            if let wanted {
                lesson.scoreScope = .pop
                practiceAfterDrop=(query,wanted.id,refresh)
            }
            return true
        } isTargeted:{dropping=$0}
        .onAppear{typing=true}
        .task(id:Scan(revision:refresh,recordings:scope.needsRecordings)){await scan()}
        .onChange(of:lesson.scoreHousehold){
            lesson.store?.set(lesson.scoreHousehold,forKey:"score.household")
            cancel();refresh+=1
        }
        .onChange(of:query){practiceAfterDrop=nil;resetResults()}
        .onChange(of:scope){resetResults();downloadedOnly=false}
        .onDisappear{cancel()}
    }
}
