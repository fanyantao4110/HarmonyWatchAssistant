import { AppItem } from '../../common/Models';
import { Repo } from '../../service/Repo';
import { Theme } from '../../common/Theme';
import { C } from '../../common/Const';
import { Store } from '../../service/Store';

@Component
export struct StoreTab {
  @Consume('navStack') stack: NavPathStack;
  @StorageLink('dark') dark: boolean = false;
  @StorageProp('statusH') statusH: number = 0;
  @State apps: AppItem[] = [];
  @State loading: boolean = true;
  @State err: string = '';
  @State seg: number = 0;
  @State keyword: string = '';
  @State tick: number = 0;
  /** 滚动控制器由 Index 传入并 bindToScrollable，标题栏的模糊效果才跟着滚动联动 */
  sc: Scroller = new Scroller();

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

  @Builder
  filterBar() {
    Column() {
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
      .margin({ top: 6 })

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
      .margin({ top: 8, bottom: 4 })
    }
    .width('100%').padding({ left: 24, right: 24 })
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      Column() {
        // 顶部标题交给系统标题栏（Index 里的 HdsNavigation.titleBar），这里不再自绘。
        // 「可下载应用 / 悬赏应用」分段器和搜索框不再是固定头部，改成列表的第一项，
        // 跟着列表一起滚（和系统应用商店一致）。
        List({ space: 8, scroller: this.sc }) {
          ListItem() {
            this.filterBar()
          }

          if (this.err.length > 0) {
            ListItem() {
              Column() {
                Text(this.err).fontSize(15).fontColor(Theme.tx2()).textAlign(TextAlign.Center)
                Text('重试').height(40).fontSize(15).fontWeight(FontWeight.Bold).fontColor('#FFFFFF')
                  .padding({ left: 22, right: 22 }).borderRadius(20).backgroundColor(Theme.blue())
                  .margin({ top: 12 }).onClick(() => { this.load(); })
              }
              .width('100%').padding({ top: 40, bottom: 20 })
              .alignItems(HorizontalAlign.Center)
            }
          } else {
            ForEach(this.filtered(), (a: AppItem) => {
              ListItem() {
                this.appCard(a)
              }.padding({ left: 8, right: 8 })
            }, (a: AppItem) => String(a.id))
          }

          ListItem() {
            Column().height(96)
          }
        }
        .layoutWeight(1)
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
        // 标题栏是 STACK 半透明压在内容上：这里不能再整块 padding 下移（否则内容永远钻不到
        // 标题栏底下，看不出通透），改用列表起始偏移，首屏照样避开标题栏，滚动时内容从底下穿过。
        .contentStartOffset(Theme.BAR_H())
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
