import { AppItem } from '../../common/Models';
import { Repo } from '../../service/Repo';
import { Theme } from '../../common/Theme';
import { C } from '../../common/Const';
import { Store } from '../../service/Store';

@Component
export struct StoreTab {
  @Consume('navStack') stack: NavPathStack;
  @StorageLink('dark') dark: boolean = false;
  @State apps: AppItem[] = [];
  @State loading: boolean = true;
  @State err: string = '';
  @State seg: number = 0;
  @State keyword: string = '';
  @State tick: number = 0;

  aboutToAppear(): void {
    this.load();
  }

  private async load(): Promise<void> {
    this.loading = true;
    this.err = '';
    try {
      const s = await Repo.load();
      this.apps = s.apps;
      Store.cfgPut('store_count', String(s.downloadable().length));
    } catch (e) {
      const er = e as Error;
      this.err = '加载失败：' + er.message;
    }
    this.loading = false;
    this.tick++;
  }

  private filtered(): AppItem[] {
    const out: AppItem[] = [];
    for (const a of this.apps) {
      if (!a.match(this.keyword.trim())) {
        continue;
      }
      if (this.seg === 0) {
        if (!a.downloadable()) {
          continue;
        }
      } else {
        if (a.downloadable()) {
          continue;
        }
        if (a.wantedDevs().length === 0) {
          continue;
        }
      }
      out.push(a);
    }
    return out;
  }

  @Builder
  appCard(a: AppItem) {
    Row() {
      Image(a.icon.length === 0 ? $r('app.media.ic_watch') : C.SITE + a.icon)
        .width(64).height(64).objectFit(ImageFit.Cover).borderRadius(8)
        .alt($r('app.media.ic_watch'))
      Column() {
        Text(a.name).fontSize(17).fontWeight(FontWeight.Bold).fontColor(Theme.tx())
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(a.subText()).fontSize(14).fontColor(Theme.tx2()).margin({ top: 4 })
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        Row() {
          Text('★').fontSize(13).fontColor(Theme.orange())
          Text(a.rating > 0 ? a.rating + '.0' : '-').fontSize(13).fontColor(Theme.orange()).margin({ left: 2 })
          Text(a.dl > 0 ? a.dl + ' 次下载' : '暂无下载').fontSize(13).fontColor(Theme.tx2()).margin({ left: 8 })
          Text(a.adaptLine()).fontSize(13).fontColor(Theme.tx2()).margin({ left: 8 })
            .layoutWeight(1).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        }.width('100%').margin({ top: 6 })
      }
      .layoutWeight(1).alignItems(HorizontalAlign.Start).margin({ left: 12 })

      Text(a.downloadable() ? '获取' : '求')
        .width(72).height(40).textAlign(TextAlign.Center)
        .fontSize(15).fontWeight(FontWeight.Bold)
        .fontColor(a.downloadable() ? '#FFFFFF' : '#8E8E93')
        .backgroundColor(a.downloadable() ? Theme.blue() : (Theme.isDark() ? '#2C2C2E' : '#E9E9EE'))
        .borderRadius(20)
        .onClick(() => {
          if (a.downloadable()) {
            this.stack.pushPathByName('detail', a.id);
          } else {
            this.stack.pushPathByName('detail', a.id);
          }
        })
    }
    .width('100%').padding(16)
    .backgroundColor(Theme.card()).borderRadius(16)
    .shadow({ radius: 6, color: '#14000000', offsetY: 1 })
    .onClick(() => {
      this.stack.pushPathByName('detail', a.id);
    })
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      Column() {
        Row() {
          Column() {
            Text('应用').fontSize(34).fontWeight(FontWeight.Bold).fontColor(Theme.tx())
            Text('为你的智能手表精选').fontSize(17).fontColor(Theme.tx2()).margin({ top: 4 })
          }.alignItems(HorizontalAlign.Start).layoutWeight(1)
          Image($r('app.media.ic_theme')).width(22).height(22)
            .width(44).height(44).padding(10).borderRadius(20).backgroundColor(Theme.card())
            .onClick(() => {
              this.getUIContext().showActionSheet({
                title: '外观',
                message: Theme.mode() === 0 ? '当前：跟随系统' : (Theme.mode() === 1 ? '当前：日间' : '当前：夜间'),
                sheets: [
                  { title: '跟随系统', action: () => { Theme.setMode(getContext(this), 0); } },
                  { title: '日间', action: () => { Theme.setMode(getContext(this), 1); } },
                  { title: '夜间', action: () => { Theme.setMode(getContext(this), 2); } }
                ]
              });
            })
        }
        .width('100%').padding({ left: 24, right: 24, top: 24, bottom: 16 })

        Row() {
          Text('可下载应用').layoutWeight(1).height(36).textAlign(TextAlign.Center)
            .fontSize(15).fontColor(this.seg === 0 ? Theme.tx() : Theme.tx2())
            .fontWeight(this.seg === 0 ? FontWeight.Bold : FontWeight.Normal)
            .backgroundColor(this.seg === 0 ? Theme.card() : Color.Transparent)
            .borderRadius(10)
            .onClick(() => { this.seg = 0; })
          Text('悬赏应用').layoutWeight(1).height(36).textAlign(TextAlign.Center)
            .fontSize(15).fontColor(this.seg === 1 ? Theme.tx() : Theme.tx2())
            .fontWeight(this.seg === 1 ? FontWeight.Bold : FontWeight.Normal)
            .backgroundColor(this.seg === 1 ? Theme.card() : Color.Transparent)
            .borderRadius(10)
            .onClick(() => { this.seg = 1; })
        }
        .width('100%').height(44).padding(4)
        .backgroundColor(Theme.seg()).borderRadius(12)
        .margin({ left: 24, right: 24 })
        .width('calc(100% - 48vp)')

        Row({ space: 10 }) {
          Image($r('app.media.ic_search')).width(20).height(20)
          TextInput({ text: this.keyword, placeholder: '搜索游戏和应用' })
            .layoutWeight(1).height(48).padding(0)
            .backgroundColor(Color.Transparent).fontSize(17).fontColor(Theme.tx())
            .placeholderColor(Theme.tx2())
            .onChange((v: string) => { this.keyword = v; })
        }
        .width('100%').height(48).padding({ left: 16, right: 16 })
        .backgroundColor(Theme.card()).borderRadius(12)
        .margin({ left: 24, right: 24, top: 0, bottom: 8 })
        .width('calc(100% - 48vp)')

        if (this.err.length > 0) {
          Column() {
            Text(this.err).fontSize(15).fontColor(Theme.tx2()).textAlign(TextAlign.Center)
            Text('重试').height(40).fontSize(15).fontWeight(FontWeight.Bold).fontColor('#FFFFFF')
              .padding({ left: 22, right: 22 }).borderRadius(20).backgroundColor(Theme.blue())
              .margin({ top: 12 }).onClick(() => { this.load(); })
          }.layoutWeight(1).justifyContent(FlexAlign.Center)
        } else {
          List({ space: 8 }) {
            ForEach(this.filtered(), (a: AppItem) => {
              ListItem() {
                this.appCard(a)
              }.padding({ left: 8, right: 8 })
            }, (a: AppItem) => String(a.id))
            ListItem() {
              Column().height(96)
            }
          }
          .layoutWeight(1)
          .scrollBar(BarState.Off)
          .edgeEffect(EdgeEffect.Spring)
        }
      }
      .width('100%').height('100%').backgroundColor(this.dark ? '#000000' : '#F2F2F7')
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])

      if (this.loading) {
        LoadingProgress().width(40).height(40).color(Theme.blue())
      }
    }
    .width('100%').height('100%')
  }
}
