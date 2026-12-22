"""黑盒验收统一检查退出结果。仅调用方创建的临时测试进程允许在失败后清理。"""
import signal
import subprocess


def clean_exit(child, app):
    # 与管理器按运行的内核选择退出信号。必须先有页面回执，再由测试端请求退出。
    # 旧版的 SIGTERM 触发 session ending，新版的 SIGINT 请求浏览器执行正常退出。
    gecko = app.name == 'IsletGecko.app'
    marker = app / 'Contents/Resources/IsletShutdownQoS'
    orderly = not gecko and marker.is_file() and marker.read_bytes() == b'1'
    requested = signal.SIGINT if orderly else signal.SIGTERM
    if child.poll() is not None:
        raise RuntimeError(f'{app.name} 在请求退出前已结束，状态 {child.returncode}')
    child.send_signal(requested)
    try:
        status = child.wait(timeout=32 if orderly else 16)
    except subprocess.TimeoutExpired:
        # 防止失败的测试污染下一轮，但决不将强制清理解释为正常收尾。
        child.kill()
        child.wait()
        raise
    if status != 0 and not (gecko and status == -signal.SIGTERM):
        raise RuntimeError(f'{app.name} 收到 {requested.name} 后退出异常，状态 {status}')
