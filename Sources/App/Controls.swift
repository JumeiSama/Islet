import SwiftUI

// 玻璃只用于可交互的表面，数据区始终使用实底。系统负责跟踪按压、焦点和透明度偏好。
// 旧系统与“减少透明度”沿用相同轮廓，保证控件布局不会随偏好变化而跳动。
private struct ControlSurface: ViewModifier {
    let fill: Color
    let primary: Bool
    #if ISLET_RENDER
    // 离屏位图无法合成窗口服务器的实时玻璃图层，使用正式应用的减少透明度外观。
    private let opaque = true
    #else
    @Environment(\.accessibilityReduceTransparency) private var opaque
    #endif
    @Environment(\.accessibilityReduceMotion) private var still
    @ViewBuilder func body(content: Content) -> some View {
        if #available(macOS 26, *), !opaque {
            content.glassEffect(.regular.tint(primary ? fill : fill.opacity(0.74)).interactive(!still), in: Capsule())
        } else {
            content.background(fill, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.ink.opacity(0.1)))
        }
    }
}

// 仅在单个控件内做反馈，不让鼠标移入触发整个环境列表重新求值。
// 悬停只改变底色，连续扫过整张表时不产生按钮跳动。
struct PressFeedback: ViewModifier {
    let pressed: Bool
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var still
    func body(content: Content) -> some View {
        content
            .brightness(enabled && pressed ? -0.07 : 0)
            .background(Color.sea.opacity(enabled && hovered ? 0.09 : 0), in: Capsule())
            .scaleEffect(still || !enabled ? 1 : pressed ? 0.985 : 1)
            .animation(still ? nil : .easeOut(duration:0.12), value: pressed)
            .animation(still ? nil : .easeOut(duration: 0.15), value: hovered)
            .opacity(enabled ? 1 : 0.48)
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
    }
}

struct ActionStyle: ButtonStyle {
    var primary = true
    var danger = false
    var compact = false
    func makeBody(configuration: Configuration) -> some View {
        let ink: Color = danger ? .danger : .sea
        let fill: Color = primary ? .action : danger ? .stopFill : .secondaryFill
        return configuration.label.font(.system(size:13, weight:.semibold))
            .foregroundStyle(primary ? .white : ink)
            .padding(.horizontal, compact ? 12 : 16).frame(height:compact ? 32 : 36)
            .modifier(ControlSurface(fill:fill, primary:primary))
            .modifier(PressFeedback(pressed:configuration.isPressed))
    }
}

struct QuietPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.modifier(PressFeedback(pressed:configuration.isPressed))
    }
}

// 行按钮采用相同宽度和文字层级，保留图标和动词，避免只靠颜色表达启停。
struct RowActionStyle:ButtonStyle {
    var running = false
    func makeBody(configuration:Configuration) -> some View {
        configuration.label.font(.system(size:13,weight:.medium))
            .foregroundStyle(running ? Color.danger : Color.sea)
            .frame(width:68,height:32)
            .modifier(PressFeedback(pressed:configuration.isPressed))
    }
}

// 用同一块选中底板在标签间移动，避免两个胶囊在过渡中同时出现。
// 保留 Button 的键盘操作和读屏选中状态。值由调用方指定，顺序可独立于存储编号。
struct LensPicker<Value: Hashable>: View {
    let label: String
    @Binding var value: Value
    let items: [(Value, String)]
    var expand = true
    @Namespace private var lens
    @FocusState private var focused: Value?
    // 自绘分段也要支持左右键。按可见顺序移动，例如编辑器中“内核测试”位于“离线实验”之前。
    private func move(_ step: Int) -> KeyPress.Result {
        guard let index = items.firstIndex(where: { $0.0 == (focused ?? value) }) else { return .ignored }
        let target = (index + step + items.count) % items.count
        value = items[target].0
        focused = items[target].0
        return .handled
    }

    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        HStack(spacing: 2) {
            ForEach(items, id: \.0) { item in
                let selected = item.0 == value
                Button { value = item.0 } label: {
                    Text(item.1).font(.system(size:13,weight:selected ? .semibold : .medium))
                        .monospacedDigit().lineLimit(1)
                        .padding(.horizontal,expand ? 4 : 10)
                        .frame(maxWidth:expand ? .infinity : nil, minHeight:30)
                        .foregroundStyle(selected ? Color.sea : Color.secondaryInk)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius:8).fill(Color.surface)
                                    .shadow(color:.black.opacity(0.055),radius:2,y:1)
                                    .matchedGeometryEffect(id:"selection", in:lens)
                            }
                        }
                }.buttonStyle(QuietPress())
                    .focused($focused, equals:item.0)
                    .onKeyPress(.leftArrow) { move(-1) }
                    .onKeyPress(.rightArrow) { move(1) }
                    .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }.padding(3).background(Color.ink.opacity(0.055),in:RoundedRectangle(cornerRadius:10))
            .animation(still ? nil : .easeInOut(duration:0.16),value:value)
            .accessibilityElement(children:.contain).accessibilityLabel(label)
    }
}

extension View {
    // 让系统开关处理拖动取消、空格键与辅助功能，避免拖动结束又触发一次点击。
    func workspaceSwitch() -> some View {
        toggleStyle(.switch).controlSize(.regular).tint(Color.action)
    }
    func board() -> some View {
        let shape = RoundedRectangle(cornerRadius:12, style:.continuous)
        return background(Color.surface).clipShape(shape)
            .overlay(shape.strokeBorder(Color.hairline).allowsHitTesting(false))

    }
}
