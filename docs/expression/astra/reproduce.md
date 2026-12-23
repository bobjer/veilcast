# Как получить те же 32 MP4

Для воспроизведения исходного опыта версии 0.3.1 используйте коммит `03b7a64`.

Запуск из корня VeilCast в Bash или Zsh. Сначала выполните команды из [описания первого опыта](../README.md#reproduction) в той же оболочке. Они создают каталог `$report` с записями, включая результаты обработки `eyes` и пары A/B. Затем подготовьте исходные изображения четырёх режимов и разложите файлы по пяти каталогам.

```bash
./macos/Checks/gaze-modes.sh build/clips "$report/modes" "$report/stills"
out=$(mktemp -d "$PWD/build/video.XXXXXX")
set -euo pipefail
mkdir -p "$out"/{A,B,C,D,E}
for run in A B; do
  cp "$report/$run/"*.mp4 "$out/$run/"
done
export_video() {
  ffmpeg -v error -nostdin -n -ss "$1" -i "$2" -an -map_metadata -1 \
    -vf "trim=end_frame=90,setpts=PTS-STARTPTS,crop=384:384:$3:$4,setsar=1" \
    -c:v libx264 -crf 10 -pix_fmt yuv420p -movflags +faststart "$out/$5.mp4"
}
while IFS=, read -r id name first last al ca bl cb adjusted gc gd; do
  if [[ $id = id ]]; then continue; fi
  if [[ $name = Johnny ]]; then clip=johnny; x=432; y=12; else clip=akiyo; x=456; y=98; fi
  for run in C D; do
    pos=$x
    if [[ $run = "$adjusted" ]]; then pos=$((x+1280)); fi
    export_video "$(awk -v f="$first" 'BEGIN{print f/30}')" "$report/eyes/$clip.mkv" "$pos" "$y" "$run/$id"
  done
done < docs/expression/results.csv
while read -r id clip col; do
  export_video 0 "$report/modes/$clip.mkv" "$((384*col))" 0 "E/$id"
done <<'END'
01 akiyo 2
02 akiyo 1
03 johnny 0
04 johnny 1
05 johnny 2
06 johnny 3
07 akiyo 3
08 akiyo 0
END
manifest="$PWD/docs/expression/astra/inputs.sha256"
(cd "$out" && shasum -a 256 -c "$manifest")
```

Каталог `stills` создаётся при запуске проверки режимов. Для этого опыта наблюдатели получили только MP4 из каталогов A–E. Каждому сеансу передавался один каталог под нейтральным именем. Файлы в нём назывались `01.mp4`, `02.mp4` и далее. Показывать ключи, GIF или отчёт до ответа нельзя, иначе проверка перестаёт быть слепой.

Для каждого MP4 в Video Understanding использованы `get_metadata` и `video_view`. Параметры просмотра приведены ниже. Для продолжения страницы передавались тот же `source_ref`, те же параметры и значение `next_cursor` в поле `cursor`.

```json
{"start": 0, "end": 3, "fps": 12, "resolution": 384, "modalities": ["frames"]}
```

[Контрольные суммы](inputs.sha256) относятся к MP4, которые получила GPT-6.3 Astra. Повторный экспорт из тех же промежуточных FFV1 на тестовом Mac дал 32 совпадения из 32. С другой версией Vision или FFmpeg файлы могут отличаться. Сумма проверяет идентичность видео. При повторном просмотре модель может дать другой ответ.
