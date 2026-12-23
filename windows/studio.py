"""VeilCast desktop controls for Windows."""
from contextlib import ExitStack
from dataclasses import replace
import queue
import threading
import time
import tkinter as tk
from tkinter import ttk

import cv2
from PIL import Image, ImageTk

from engine import Settings, Processor, cameras, audio_devices, start_audio, open_camera, virtual_camera


MODES = ("Выключено", "В камеру с паузами", "Прямо в камеру", "Видео звонка", "Чтение с экрана")


class Studio:
    def __init__(self, root, check=False):
        self.root = root
        self.root.title("VeilCast")
        width = max(800, min(root.winfo_screenwidth() - 40, 1080))
        height = max(600, min(root.winfo_screenheight() - 80, 720))
        self.root.geometry(f"{width}x{height}")
        self.root.minsize(800, 600)
        self.settings = Settings()
        self.lock = threading.Lock()
        self.stop_event = threading.Event()
        self.worker = None
        self.frames = queue.Queue(maxsize=1)
        self.events = queue.Queue()
        self.camera_list = []
        self.inputs = []
        self.outputs = []
        self.closing = False
        self.photo = None
        self._build()
        self.root.protocol("WM_DELETE_WINDOW", self.close)
        self.root.after(40, self._poll)
        if not check:
            self.root.after(100, self.refresh_devices)

    def _build(self):
        style = ttk.Style(self.root)
        if "clam" in style.theme_names():
            style.theme_use("clam")
        style.configure("TFrame", background="#f4f5f8")
        style.configure("TLabel", background="#f4f5f8", foreground="#202638", font=("Segoe UI", 10))
        style.configure("Title.TLabel", font=("Segoe UI", 19, "bold"))
        style.configure("Hint.TLabel", foreground="#657086", font=("Segoe UI", 9))
        style.configure("TButton", padding=(10, 7), font=("Segoe UI", 10))
        style.configure("Accent.TButton", padding=(10, 9), font=("Segoe UI", 10, "bold"))
        self.root.configure(bg="#f4f5f8")
        outer = ttk.Frame(self.root, padding=18)
        outer.pack(fill="both", expand=True)
        header = ttk.Frame(outer)
        header.pack(fill="x", pady=(0, 12))
        ttk.Label(header, text="VeilCast", style="Title.TLabel").pack(side="left")
        self.status = tk.StringVar(value="Камера выключена")
        ttk.Label(header, textvariable=self.status, style="Hint.TLabel").pack(side="right")
        body = ttk.Frame(outer)
        body.pack(fill="both", expand=True)
        left = ttk.Frame(body, width=360)
        left.pack(side="left", fill="y", padx=(0, 18))
        left.pack_propagate(False)
        right = ttk.Frame(body)
        right.pack(side="left", fill="both", expand=True)
        self.preview = tk.Label(right, text="Предпросмотр появится после запуска", bg="#202533", fg="#cbd3e2", font=("Segoe UI", 11))
        self.preview.pack(fill="both", expand=True)
        self.preview.configure(width=1, height=1, wraplength=310)
        ttk.Label(right, text="В приложении для звонка выбери OBS Virtual Camera. OBS Studio можно оставить закрытой.", style="Hint.TLabel", wraplength=600).pack(anchor="w", pady=(9, 0))

        ttk.Label(left, text="Камера").pack(anchor="w")
        row = ttk.Frame(left)
        row.pack(fill="x", pady=(3, 12))
        self.camera = ttk.Combobox(row, state="readonly")
        self.camera.pack(side="left", fill="x", expand=True)
        ttk.Button(row, text="↻", width=3, command=self.refresh_devices).pack(side="left", padx=(5, 0))
        ttk.Label(left, text="Направление взгляда").pack(anchor="w")
        self.mode = ttk.Combobox(left, values=MODES, state="readonly")
        self.mode.current(self.settings.mode)
        self.mode.pack(fill="x", pady=(3, 8))
        self.mode.bind("<<ComboboxSelected>>", lambda _e: self._set(mode=self.mode.current()))
        self._slider(left, "Сила взгляда", "gaze", 0, 1)
        self._slider(left, "Высота взгляда", "height", -.25, .25)
        self._slider(left, "Блики в глазах", "eyes", 0, 1)
        self._slider(left, "Плечи", "shoulders", 0, 1)
        self._slider(left, "Выражение лица", "expression", 0, 1)
        self._slider(left, "Громкость эха клавиш", "clicks", 0, 1)
        ttk.Label(left, text="Текст отражения").pack(anchor="w")
        self.reflection = tk.StringVar(value=self.settings.text)
        self.reflection.trace_add("write", lambda *_: self._set(text=self.reflection.get()))
        ttk.Entry(left, textvariable=self.reflection).pack(fill="x", pady=(2, 7))
        self.bypass = tk.BooleanVar(value=False)
        ttk.Checkbutton(left, text="Без обработки", variable=self.bypass, command=lambda: self._set(bypass=self.bypass.get())).pack(anchor="w")
        audio = ttk.LabelFrame(left, text="Звук (необязательно)", padding=8)
        audio.pack(fill="x", pady=(8, 8))
        self.echo_enabled = tk.BooleanVar(value=False)
        self.echo_toggle = ttk.Checkbutton(audio, text="Эхо клавиш", variable=self.echo_enabled)
        self.echo_toggle.pack(anchor="w")
        self.input_choice = ttk.Combobox(audio, state="readonly")
        self.input_choice.pack(fill="x", pady=(0, 4))
        self.output_choice = ttk.Combobox(audio, state="readonly")
        self.output_choice.pack(fill="x")
        self.audio_status = tk.StringVar(value="Эхо клавиш выключено")
        ttk.Label(audio, textvariable=self.audio_status, style="Hint.TLabel", wraplength=310).pack(anchor="w", pady=(5, 0))
        buttons = ttk.Frame(right)
        buttons.pack(fill="x", pady=(3, 0))
        self.start_button = ttk.Button(buttons, text="Включить для звонка", style="Accent.TButton", command=lambda: self.start(True))
        self.start_button.pack(fill="x")
        row = ttk.Frame(right)
        row.pack(fill="x", pady=(5, 0))
        self.preview_button = ttk.Button(row, text="Только предпросмотр", command=lambda: self.start(False))
        self.preview_button.pack(side="left", fill="x", expand=True)
        self.stop_button = ttk.Button(row, text="Остановить", command=self.stop, state="disabled")
        self.stop_button.pack(side="left", padx=(5, 0))

    def _slider(self, parent, label, field, low, high):
        row = ttk.Frame(parent)
        row.pack(fill="x")
        ttk.Label(row, text=label).pack(side="left")
        value = tk.DoubleVar(value=getattr(self.settings, field))
        ttk.Scale(row, from_=low, to=high, variable=value, command=lambda _v: self._set(**{field: value.get()})).pack(side="right", fill="x", expand=True, padx=(12, 0))

    def _set(self, **values):
        with self.lock:
            self.settings = replace(self.settings, **values)

    def _settings(self):
        with self.lock:
            return self.settings

    def refresh_devices(self):
        if self.worker and self.worker.is_alive():
            return
        try:
            self.camera_list = cameras()
            self.inputs, self.outputs = audio_devices()
            self.camera["values"] = [name for _, name in self.camera_list]
            if self.camera_list:
                self.camera.current(0)
            self.input_choice["values"] = ["Микрофон выключен"] + [name for _, name in self.inputs]
            self.output_choice["values"] = ["Выход не выбран"] + [name for _, name in self.outputs]
            self.input_choice.current(0)
            self.output_choice.current(1 if len(self.outputs) == 1 else 0)
            self.status.set("Выбери камеру и запусти предпросмотр" if self.camera_list else "Камеры не найдены")
        except Exception as exc:
            self.status.set(f"Не удалось получить устройства: {exc}")

    def start(self, use_virtual):
        if self.worker and self.worker.is_alive():
            return
        camera_idx = self.camera.current()
        if camera_idx < 0 or camera_idx >= len(self.camera_list):
            self.status.set("Сначала выбери камеру")
            return
        in_idx, out_idx = self.input_choice.current(), self.output_choice.current()
        if self.echo_enabled.get() and (in_idx <= 0 or out_idx <= 0):
            self.status.set("Для эха выбери микрофон и стереодинамики")
            return
        audio = (self.inputs[in_idx - 1][0], self.outputs[out_idx - 1][0]) if self.echo_enabled.get() else None
        self.audio_status.set("Калибровка 6 секунд: нажимай клавиши молча. Образцов: 0" if audio else "Эхо клавиш выключено")
        for control in (self.input_choice, self.output_choice):
            control.configure(state="disabled")
        self.stop_event.clear()
        self.echo_toggle.configure(state="disabled")
        self.start_button.configure(state="disabled")
        self.preview_button.configure(state="disabled")
        self.stop_button.configure(state="normal")
        self.status.set("Запуск камеры…")
        self.worker = threading.Thread(target=self._run, args=(self.camera_list[camera_idx][0], use_virtual, audio), daemon=True)
        self.worker.start()

    def _run(self, index, use_virtual, audio):
        capture = None
        try:
            with ExitStack() as stack:
                capture = open_camera(index)
                stack.callback(capture.release)
                proc = stack.enter_context(Processor())
                if audio:
                    stack.enter_context(start_audio(audio[0], audio[1], proc.seed, self._settings,
                                                    lambda result: self.events.put(("audio", result)), on_click=proc.note_echo))
                output = None
                started = time.monotonic()
                self.events.put(("status", "Камера работает"))
                while not self.stop_event.is_set():
                    ok, frame = capture.read()
                    if not ok or frame is None:
                        raise RuntimeError("Не удалось прочитать кадр камеры")
                    frame = proc.process(frame, time.monotonic() - started, self._settings())
                    if use_virtual and output is None:
                        height, width = frame.shape[:2]
                        fps = capture.get(cv2.CAP_PROP_FPS)
                        if not fps or fps != fps or fps < 1 or fps > 120:
                            fps = 30
                        output = stack.enter_context(virtual_camera(width, height, fps))
                        self.events.put(("status", "Виртуальная камера работает"))
                    if output:
                        output.send(frame)
                    rgb = cv2.cvtColor(frame, cv2.COLOR_BGR2RGB)
                    try:
                        self.frames.get_nowait()
                    except queue.Empty:
                        pass
                    try:
                        self.frames.put_nowait(rgb)
                    except queue.Full:
                        pass
        except Exception as exc:
            if not self.stop_event.is_set():
                self.events.put(("error", str(exc)))
        finally:
            self.events.put(("done", None))

    def stop(self):
        self.stop_event.set()
        self.status.set("Остановка…")
        self.stop_button.configure(state="disabled")

    def close(self):
        self.closing = True
        if self.worker and self.worker.is_alive():
            self.stop()
        else:
            self.root.destroy()

    def _poll(self):
        try:
            while True:
                kind, message = self.events.get_nowait()
                if kind == "status":
                    self.status.set(message)
                elif kind == "audio":
                    count = message & 0xff
                    if message & 0x100:
                        text = (f"Эхо клавиш работает. Образцов: {count}" if count else
                                "Образцов нет — останови и запусти заново для калибровки")
                    else:
                        text = f"Калибровка 6 секунд: нажимай клавиши молча. Образцов: {count}"
                    self.audio_status.set(text)
                elif kind == "error":
                    self.status.set(f"Ошибка: {message}")
                elif kind == "done":
                    self.echo_toggle.configure(state="normal")
                    self.input_choice.configure(state="readonly")
                    self.output_choice.configure(state="readonly")
                    self.audio_status.set("Эхо клавиш выключено")
                    self.start_button.configure(state="normal")
                    self.preview_button.configure(state="normal")
                    self.stop_button.configure(state="disabled")
                    if not self.status.get().startswith("Ошибка:"):
                        self.status.set("Камера выключена")
                    self.preview.configure(image="", text="Предпросмотр появится после запуска")
                    self.photo = None
        except queue.Empty:
            pass
        try:
            frame = self.frames.get_nowait()
            if self.worker and self.worker.is_alive() and not self.stop_event.is_set():
                image = Image.fromarray(frame)
                image.thumbnail((max(1, self.preview.winfo_width()), max(1, self.preview.winfo_height())))
                self.photo = ImageTk.PhotoImage(image)
                self.preview.configure(image=self.photo, text="")
        except queue.Empty:
            pass
        if self.closing and (not self.worker or not self.worker.is_alive()):
            self.root.destroy()
            return
        self.root.after(40, self._poll)


def run(check=False, headless=False):
    root = tk.Tk()
    studio = Studio(root, check=check or headless)
    if headless:
        # Windows services / SSH session 0 cannot map a window to the user's desktop.
        root.update_idletasks()
        studio.mode.current(3)
        studio.mode.event_generate("<<ComboboxSelected>>")
        studio.reflection.set("Тест")
        root.update()
        if studio._settings().mode != 3 or studio._settings().text != "Тест" or studio.worker:
            raise RuntimeError("VeilCast UI settings test failed")
        # Exercise the real start/stop controls, with neither capture nor playback.
        studio.camera_list, studio.inputs, studio.outputs = [(1, "test")], [(2, "in")], [(3, "out")]
        for widget, names in ((studio.camera, ["test"]), (studio.input_choice, ["off", "in"]),
                              (studio.output_choice, ["off", "out"])):
            widget["values"] = names
            widget.current(len(names) - 1)
        starts = []
        studio._run = lambda *args: starts.append(args)
        for enabled in (False, True):
            studio.echo_enabled.set(enabled)
            studio.start(True)
            studio.worker.join(1)
            studio.events.put(("done", None))
            studio._poll()
        if starts != [(1, True, None), (1, True, (2, 3))] or studio.echo_toggle.instate(["disabled"]):
            raise RuntimeError("VeilCast echo controls test failed")
        print("Headless controls OK. No desktop visibility check.")
        root.after(300, root.destroy)
    elif check:
        root.update()
        for widget in (studio.start_button, studio.stop_button, studio.output_choice):
            if not widget.winfo_ismapped() or widget.winfo_rooty() + widget.winfo_height() > root.winfo_rooty() + root.winfo_height():
                raise RuntimeError("Key control outside visible window")
        print("VeilCast UI ready", root.winfo_width(), root.winfo_height())
        root.after(500, root.destroy)
    root.mainloop()
