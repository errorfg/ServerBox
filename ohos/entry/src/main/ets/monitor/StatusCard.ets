import { Snapshot } from './MonitorData';

const storage = new LocalStorage();

@Entry(storage)
@Component
struct StatusCard {
  @LocalStorageProp('title') title: string = 'ServerBox';
  @LocalStorageProp('cardIndex') cardIndex: string = '';
  @LocalStorageProp('mode') mode: string = '';
  @LocalStorageProp('choices') choices: string[] = [];
  @LocalStorageProp('metric') metricName: string = '';
  @LocalStorageProp('wide') wide: boolean = false;
  @LocalStorageProp('status') status: string = 'empty';
  @LocalStorageProp('data') data: Snapshot = new Snapshot();

  private message(action: string, choice: number = -1): void {
    postCardAction(this, { action: 'message', params: { action: action, choice: String(choice) } });
  }

  private launch(): void {
    postCardAction(this, { action: 'router', abilityName: 'EntryAbility' });
  }

  @Builder
  picker() {
    Row() {
      Text($r('app.string.card_pick')).fontSize(12).fontWeight(FontWeight.Bold).fontColor('#F4F8FF')
        .layoutWeight(1).minFontSize(9).maxFontSize(13).maxLines(1)
      Text($r('app.string.card_all')).fontSize(11).fontWeight(FontWeight.Medium).fontColor('#68E7C0')
        .padding({ top: 5, bottom: 5, left: 7, right: 7 }).backgroundColor('#2449DCB2').borderRadius(12)
        .onClick(() => this.message('all'))
    }.height(28).width('100%')
    List({ space: 4 }) {
      ForEach(this.choices, (name: string, index: number) => {
        ListItem() {
          Row({ space: 5 }) {
            Text(name).fontSize(12).fontColor('#E2ECFF').maxLines(1).layoutWeight(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Text('›').fontSize(16).fontColor('#90ACCD')
          }.height(31).width('100%').padding({ left: 9, right: 9 })
          .backgroundColor('#11CCDEFF').borderRadius(9)
          .onClick(() => this.message('select', index))
        }
      }, (name: string, index: number) => String(index) + name)
    }.width('100%').layoutWeight(1).lanes(this.wide ? 2 : 1, 5)
  }

  @Builder
  header() {
    Row({ space: 6 }) {
      Row().width(7).height(7).borderRadius(4)
        .backgroundColor(this.status === 'ready' ? '#51E4AD' : this.status === 'loading' ? '#69B9FF' : '#FFB86A')
      Row({ space: 3 }) {
        Text(this.mode === 'all' ? $r('app.string.card_all') :
          this.mode === 'peak' && !this.title ? $r('app.string.card_peak') : this.title)
          .minFontSize(10).maxFontSize(this.wide ? 16 : 14).fontWeight(FontWeight.Bold)
          .fontColor('#F4F8FF').maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).flexShrink(1)
        if (this.mode !== 'peak' && this.status !== 'empty') {
          Text('⌄').fontSize(12).fontColor('#9FB7D1')
        }
      }.layoutWeight(1).height(24)
      .onClick(() => {
        if (this.mode === 'peak' || this.status === 'empty') this.launch()
        else this.message('configure')
      })
      Text('↻').fontSize(18).fontColor('#BAD5F4').width(26).height(24)
        .textAlign(TextAlign.Center).backgroundColor('#14BCD9FF').borderRadius(12)
        .onClick(() => this.message('refresh'))
    }.width('100%')
  }

  @Builder
  trend(path: string, tint: string) {
    Shape() {
      Path().commands(path).stroke(tint).strokeWidth('1.25px').fillOpacity(0)
    }.viewPort({ x: 0, y: 0, width: '120px', height: '20px' })
    .width('100%').height('100%')
  }

  @Builder
  metric(label: ResourceStr, value: string, tint: string, path: string, second: string) {
    Column() {
      Row({ space: 4 }) {
        Row().width(5).height(5).borderRadius(3).backgroundColor(tint)
        Text(label).fontSize(this.wide ? 10 : 11).fontColor('#BED0E3').maxLines(1)
        Text(value).layoutWeight(1).fontSize(this.wide ? 11 : 12).minFontSize(8).maxFontSize(12)
          .maxLines(1).fontWeight(FontWeight.Medium).fontColor('#FAFCFF').textAlign(TextAlign.End)
      }.width('100%')
      if (this.wide) {
        if (path.length > 0) {
          Stack() {
            this.trend(path, tint)
            if (second.length > 0) {
              this.trend(second, '#70DAE2')
            }
          }.width('100%').layoutWeight(1)
        } else {
          Text($r('app.string.card_no_history')).layoutWeight(1).fontSize(9).fontColor('#8DA4BD')
        }
      }
    }
    .width('100%').layoutWeight(1).justifyContent(FlexAlign.Center)
    .padding(this.wide ? { left: 7, right: 7, top: 3, bottom: 3 } : 0)
    .backgroundColor(this.wide ? '#0EDEEEFF' : Color.Transparent).borderRadius(9)
  }

  @Builder
  readings() {
    if (this.wide) {
      Column({ space: 4 }) {
        Row({ space: 5 }) {
          this.metric('CPU', this.data.cpu, '#52DCA6', this.data.cpuPath, '')
          this.metric($r('app.string.card_memory'), this.data.memory, '#61ADFF', this.data.memoryPath, '')
        }.layoutWeight(1).width('100%')
        Row({ space: 5 }) {
          this.metric($r('app.string.card_disk'), this.data.disk, '#FFB764', this.data.diskPath, '')
          this.metric($r('app.string.card_network'), this.data.network, '#C399FF', this.data.rxPath, this.data.txPath)
        }.layoutWeight(1).width('100%')
      }.width('100%').layoutWeight(1).onClick(() => this.launch())
    } else {
      Column() {
        this.metric('CPU', this.data.cpu, '#52DCA6', '', '')
        this.metric($r('app.string.card_memory'), this.data.memory, '#61ADFF', '', '')
        this.metric($r('app.string.card_disk'), this.data.disk, '#FFB764', '', '')
        this.metric($r('app.string.card_network'), this.data.network, '#C399FF', '', '')
      }.width('100%').layoutWeight(1).onClick(() => this.launch())
    }
  }

  @Builder
  footer() {
    Row({ space: 2 }) {
      Column() {
        if (this.data.time.length > 0) {
          Text(this.data.time).fontSize(9).maxLines(1).fontColor('#A1B6CD')
        }
        if (this.status !== 'ready') {
          Text(this.status === 'loading' ? $r('app.string.card_loading') :
            this.status === 'auth' ? $r('app.string.card_auth') :
            this.status === 'unsupported' ? $r('app.string.card_unsupported') : $r('app.string.card_offline'))
            .fontSize(9).fontColor(this.status === 'loading' ? '#8AC9FF' : '#FFBA70').maxLines(1)
        }
      }.alignItems(HorizontalAlign.Start).layoutWeight(1).onClick(() => this.launch())
      if (this.mode === 'peak') {
        Row({ space: 2 }) {
          Text('↑').fontSize(10).fontColor('#FFBF7E')
          Text(this.metricName === 'cpu' ? 'CPU' : this.metricName === 'memory' ? $r('app.string.card_memory') :
            this.metricName === 'disk' ? $r('app.string.card_disk') : 'TOP')
            .fontSize(10).fontColor('#FFBF7E').fontWeight(FontWeight.Medium)
        }.padding({ left: 5, right: 5, top: 2, bottom: 2 }).backgroundColor('#20FFB764').borderRadius(6)
      }
      if (this.cardIndex.length > 0) {
        Text(this.cardIndex).fontColor('#C3D4EA').fontSize(10).maxLines(1).margin({ left: 3 })
        if (this.wide || this.mode === 'all') {
          Text($r('app.string.card_online')).fontSize(10).fontColor('#9FB7D1')
        }
      }
    }.width('100%').height(24)
  }

  build() {
    Column({ space: 4 }) {
      if (this.status === 'choose') {
        this.picker()
      } else {
        this.header()
        if (this.status === 'empty') {
          Text($r('app.string.card_empty')).fontSize(12).fontColor('#BBCDE5')
            .layoutWeight(1).textAlign(TextAlign.Center).onClick(() => this.launch())
        } else {
          this.readings()
          this.footer()
        }
      }
    }
    .width('100%').height('100%')
    .padding({ left: 12, right: 12, top: 9, bottom: 7 })
    .linearGradient({ angle: 140, colors: [['#192F49', 0], ['#101D30', 0.52], ['#171B30', 1]] })
  }
}
