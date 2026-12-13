import { Theme } from '../common/Theme';

@CustomDialog
export struct AccountDialog {
  controller: CustomDialogController;
  title: string = '华为账号';
  desc: string = '连接前必须填写正确的华为账号 ID。它不是手机号、邮箱、设备 UDID 或随意填写的数字。不知道账号 ID 时请点击下方“获取”自行查询；因乱填信息造成的连接或设备问题需由用户自行承担。';
  value: string = '';
  /** 从网页取回 ID 重新弹窗时，说明一下输入框里的值是刚填进去的 */
  tip: string = '';
  onSave: (id: string) => void = (id: string) => {};
  onGet: () => void = () => {};
  @State input: string = '';

  aboutToAppear(): void {
    this.input = this.value;
  }

  build() {
    Column() {
      Text(this.title)
        .fontSize(20).fontWeight(FontWeight.Bold).fontColor(Theme.tx()).margin({ bottom: 10 })
      Text(this.desc)
        .fontSize(13).fontColor(Theme.tx2()).lineHeight(19).textAlign(TextAlign.Center)
      TextInput({ text: this.input, placeholder: '华为账号ID' })
        .type(InputType.Number)
        .height(52).margin({ top: 16 })
        .backgroundColor(Theme.isDark() ? '#2C2C2E' : '#F2F2F7')
        .fontColor(Theme.tx())
        .onChange((v: string) => { this.input = v; })
      if (this.tip.length > 0) {
        Text(this.tip)
          .fontSize(12).fontColor(Theme.blue()).lineHeight(17).margin({ top: 6 })
          .textAlign(TextAlign.Center)
      }
      Text('获取')
        .fontSize(15).fontWeight(FontWeight.Bold).fontColor(Theme.blue())
        .width('100%').height(52).textAlign(TextAlign.Center)
        .onClick(() => { this.onGet(); })
      Row({ space: 12 }) {
        Text('取消')
          .fontSize(15).fontWeight(FontWeight.Bold).fontColor(Theme.blue())
          .layoutWeight(1).height(48).textAlign(TextAlign.Center)
          .borderRadius(14).backgroundColor(Theme.isDark() ? '#2C2C2E' : '#F2F2F7')
          .onClick(() => { this.controller.close(); })
        Text('保存')
          .fontSize(15).fontWeight(FontWeight.Bold).fontColor('#FFFFFF')
          .layoutWeight(1).height(48).textAlign(TextAlign.Center)
          .borderRadius(14).backgroundColor(Theme.blue())
          .onClick(() => {
            if (!/^\d{1,19}$/.test(this.input.trim())) {
              return;
            }
            this.onSave(this.input.trim());
            this.controller.close();
          })
      }.width('100%').margin({ top: 18 })
    }
    .width('100%')
    .padding({ left: 22, right: 22, top: 20, bottom: 18 })
    .backgroundColor(Theme.card())
    .borderRadius(22)
  }
}

@CustomDialog
export struct InputDialog {
  controller: CustomDialogController;
  title: string = '';
  desc: string = '';
  placeholder: string = '';
  value: string = '';
  numberOnly: boolean = false;
  onSave: (text: string) => void = (t: string) => {};
  @State input: string = '';

  aboutToAppear(): void {
    this.input = this.value;
  }

  build() {
    Column() {
      Text(this.title)
        .fontSize(20).fontWeight(FontWeight.Bold).fontColor(Theme.tx()).margin({ bottom: 10 })
      if (this.desc.length > 0) {
        Text(this.desc)
          .fontSize(13).fontColor(Theme.tx2()).lineHeight(19).textAlign(TextAlign.Center)
      }
      TextInput({ text: this.input, placeholder: this.placeholder })
        .type(this.numberOnly ? InputType.Number : InputType.Normal)
        .height(52).margin({ top: 16 })
        .backgroundColor(Theme.isDark() ? '#2C2C2E' : '#F2F2F7')
        .fontColor(Theme.tx())
        .onChange((v: string) => { this.input = v; })
      Row({ space: 12 }) {
        Text('取消')
          .fontSize(15).fontWeight(FontWeight.Bold).fontColor(Theme.blue())
          .layoutWeight(1).height(48).textAlign(TextAlign.Center)
          .borderRadius(14).backgroundColor(Theme.isDark() ? '#2C2C2E' : '#F2F2F7')
          .onClick(() => { this.controller.close(); })
        Text('保存')
          .fontSize(15).fontWeight(FontWeight.Bold).fontColor('#FFFFFF')
          .layoutWeight(1).height(48).textAlign(TextAlign.Center)
          .borderRadius(14).backgroundColor(Theme.blue())
          .onClick(() => {
            this.onSave(this.input.trim());
            this.controller.close();
          })
      }.width('100%').margin({ top: 18 })
    }
    .width('100%')
    .padding({ left: 22, right: 22, top: 20, bottom: 18 })
    .backgroundColor(Theme.card())
    .borderRadius(22)
  }
}

@Component
export struct ProgressOverlay {
  @Prop visible: boolean = false;
  @Prop pct: number = 0;
  @Prop message: string = '';
  /** 表盘替换这类长事务给个「取消」，普通安装不显示 */
  @Prop cancellable: boolean = false;
  onCancel: () => void = () => {};

  build() {
    if (this.visible) {
      Stack() {
        Column().width('100%').height('100%').backgroundColor('#66000000')
        Column() {
          Text('获取并安装').fontSize(18).fontWeight(FontWeight.Bold).fontColor(Theme.tx())
          Text(this.message).fontSize(13).fontColor(Theme.tx2()).margin({ top: 8 }).maxLines(3)
          Progress({ value: this.pct, total: 100, type: ProgressType.Linear })
            .width('100%').margin({ top: 14 }).color(Theme.blue())
          Text(this.pct + '%').fontSize(12).fontColor(Theme.tx2()).margin({ top: 6 })
          if (this.cancellable) {
            Text('取消').fontSize(14).fontWeight(FontWeight.Bold).fontColor(Theme.tx2())
              .width('100%').height(40).textAlign(TextAlign.Center)
              .borderRadius(12).backgroundColor(Theme.isDark() ? '#2C2C2E' : '#F2F2F7')
              .margin({ top: 14 })
              .onClick(() => {
                this.onCancel();
              })
          }
        }
        .width(280).padding(20).backgroundColor(Theme.card()).borderRadius(18)
      }
      .width('100%').height('100%')
      .position({ x: 0, y: 0 })
    }
  }
}

@Component
export struct Chip {
  @Prop text: string = '';
  @Prop on: boolean = false;

  build() {
    Text(this.text)
      .fontSize(12)
      .fontColor(this.on ? Theme.blue() : Theme.tx2())
      .padding({ left: 10, right: 10, top: 6, bottom: 6 })
      .borderRadius(12)
      .backgroundColor(Theme.isDark() ? '#2C2C2E' : '#F2F2F7')
  }
}

/** 选项对话框的一行 */
export class ChoiceOption {
  title: string = '';
  desc: string = '';
  danger: boolean = false;
  /** 只展示、不可点（替换法里用来看「为什么这块表盘不能选」） */
  disabled: boolean = false;

  constructor(title: string, desc: string, danger: boolean, disabled?: boolean) {
    this.title = title;
    this.desc = desc;
    this.danger = danger;
    this.disabled = disabled === undefined ? false : disabled;
  }
}

/**
 * 通用选项弹窗，替换系统 ActionSheet。
 * 系统 ActionSheet 是纯文字列表、跟应用主题完全不搭；这里做成卡片 + 图标行 + 副标题。
 */
@CustomDialog
export struct ChoiceDialog {
  controller: CustomDialogController;
  title: string = '';
  message: string = '';
  options: ChoiceOption[] = [];
  onPick: (index: number) => void = (i: number) => {};

  build() {
    Column() {
      Row() {
        Column() {
          Text(this.title).fontSize(19).fontWeight(FontWeight.Bold).fontColor(Theme.tx())
          if (this.message.length > 0) {
            Text(this.message).fontSize(12).fontColor(Theme.tx2()).margin({ top: 4 }).maxLines(2)
          }
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        Text('✕').fontSize(16).fontColor(Theme.tx2()).width(32).height(32)
          .textAlign(TextAlign.Center).borderRadius(16)
          .backgroundColor(Theme.isDark() ? '#2C2C2E' : '#F2F2F7')
          .onClick(() => { this.controller.close(); })
      }.width('100%')

      // 选项可能很多（表盘列表能到几十条）：必须能滚动 + 限高，
      // 否则整块内容把弹窗顶出屏幕，取消/关闭按钮全被挤掉。
      List({ space: 0 }) {
        ForEach(this.options, (o: ChoiceOption, i: number) => {
          ListItem() {
            Row() {
              Column() {
                Text(o.title).fontSize(15).fontWeight(FontWeight.Medium)
                  .fontColor(o.disabled ? Theme.tx2() : (o.danger ? '#E84026' : Theme.tx())).maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                if (o.desc.length > 0) {
                  Text(o.desc).fontSize(11).fontColor(Theme.tx2()).margin({ top: 3 }).maxLines(2)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                }
              }.layoutWeight(1).alignItems(HorizontalAlign.Start)
              Text(o.disabled ? '✕' : '›').fontSize(18)
                .fontColor(o.disabled ? '#8E8E93' : Theme.tx2()).margin({ left: 8 })
            }
            .width('100%').padding({ left: 16, right: 14, top: 12, bottom: 12 })
            .borderRadius(14)
            .backgroundColor(Theme.isDark() ? '#2C2C2E' : '#F2F2F7')
            .margin({ top: 8 })
            .opacity(o.disabled ? 0.5 : 1)
            .onClick(() => {
              if (o.disabled) {
                return;
              }
              this.controller.close();
              this.onPick(i);
            })
          }
        }, (o: ChoiceOption, i: number) => o.title + i)
      }
      .width('100%').margin({ top: 12 })
      .constraintSize({ maxHeight: 420 })
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
    }
    .width('100%')
    .padding({ left: 18, right: 18, top: 20, bottom: 18 })
    .backgroundColor(Theme.card())
    .borderRadius(22)
  }
}

/** 通用提示弹窗，替换系统 AlertDialog（同样带主题卡片样式） */
@CustomDialog
export struct TipDialog {
  controller: CustomDialogController;
  title: string = '';
  message: string = '';
  okText: string = '知道了';
  /** 非空时多一个次级按钮（替换法确认用），点它只关闭弹窗 */
  cancelText: string = '';
  onOk: () => void = () => {};
  onCancel: () => void = () => {};

  build() {
    Column() {
      Text(this.title).fontSize(19).fontWeight(FontWeight.Bold).fontColor(Theme.tx())
      Text(this.message).fontSize(13).fontColor(Theme.tx2()).lineHeight(20)
        .margin({ top: 10 }).textAlign(TextAlign.Center)
      Text(this.okText).fontSize(15).fontWeight(FontWeight.Bold).fontColor('#FFFFFF')
        .width('100%').height(48).textAlign(TextAlign.Center)
        .borderRadius(14).backgroundColor(Theme.blue()).margin({ top: 20 })
        .onClick(() => {
          this.controller.close();
          this.onOk();
        })
      if (this.cancelText.length > 0) {
        Text(this.cancelText).fontSize(15).fontColor(Theme.tx2())
          .width('100%').height(44).textAlign(TextAlign.Center)
          .margin({ top: 6 })
          .onClick(() => {
            this.controller.close();
            this.onCancel();
          })
      }
    }
    .width('100%')
    .padding({ left: 22, right: 22, top: 22, bottom: 18 })
    .backgroundColor(Theme.card())
    .borderRadius(22)
  }
}
