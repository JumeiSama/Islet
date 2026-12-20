"""用同一组路径生成全部 Islet 矢量配色，构建 Mac 应用时可直接用生成好的资源。"""
from pathlib import Path

root = Path(__file__).resolve().parents[1]
# 三段互不接触的轮廓采用相同斜率和等宽留白。两端旋转对称，
# 让没有渐变的单色版与 16 像素网站图标也能保留全部切口。
planes = (
    "M222 396 Q222 360 257 340 L558 166 Q601 141 601 191 V310 L222 529Z",
    "M222 594 L802 259 V430 L222 765Z",
    "M423 714 L802 495 V628 Q802 664 767 684 L466 858 Q423 883 423 833Z",
)
tile = "M512 0C291 0 180 0 90 90S0 291 0 512s0 332 90 422 201 90 422 90 332 0 422-90 90-201 90-422 0-332-90-422S733 0 512 0Z"
# 两个底色控制极浅的表面明暗。三段标志由上至下逐级降低明度。
colors = {
    "graphite": ("303B50","0B1221","FFFFFF","C2DBEB","76C4CB"),
    "white": ("FFFFFF","E5EBF2","152238","28516B","337F86"),
    "blue": ("476895","1D355D","FFFFFF","C5DEFF","83B5F4"),
    "sage": ("426F64","173F39","FFFFFF","C3E6DA","80C5AB"),
    "iris": ("776C96","3E365E","FFFFFF","E3DBFF","BAA6E2"),
    "sand": ("91755A","544331","FFFFFF","F9E7C9","DDB482"),
}

def svg(name, palette):
    body = ['<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024">',
            '  <title>Islet · ' + name + '</title>']
    if palette:
        a,b,*inks = palette
        body.extend(['  <defs><linearGradient id="tile" x1="0.21" y1="0" x2="0.76" y2="1">',
                     f'    <stop stop-color="#{a}"/><stop offset="1" stop-color="#{b}"/>',
                     '  </linearGradient></defs>', f'  <path fill="url(#tile)" d="{tile}"/>'])
    else:
        inks = ['162437']*3
    body.extend(f'  <path fill="#{ink}" d="{path}"/>' for ink,path in zip(inks,planes))
    return '\n'.join(body+['</svg>',''])

if __name__ == '__main__':
    folder = root/'Design/Logo'
    folder.mkdir(parents=True,exist_ok=True)
    for name,palette in colors.items():
        filename = "Islet.svg" if name=="graphite" else f"Islet-{name}.svg"
        (folder/filename).write_text(svg(name,palette))
    (folder/'Islet-mono.svg').write_text(svg('Mono',None))
    for target in [root/'Resources/Islet.svg',root/'Site/islet.svg']:
        target.write_bytes((folder/'Islet.svg').read_bytes())
