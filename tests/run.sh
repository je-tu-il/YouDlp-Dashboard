#!/bin/sh
# Lance la suite en 4 groupes parallèles (~20 s). Sortie : une ligne par test, puis le détail des échecs.
cd "$(dirname "$0")/.." || exit 1
T=$(mktemp -d); export PYTHONIOENCODING=utf-8
FAKE_YTDLP=$(python -c 'import sys; sys.path.insert(0,"tests"); import test_app; print(test_app.fake_ytdlp())') || exit 1; export FAKE_YTDLP PYTHONDONTWRITEBYTECODE=1
all=$(grep -oE 'def test_\w+' tests/test_app.py | sed 's/def //' | grep -vE 'test_mp4_then_mp3|test_progress_is|test_locked_partial')
for g in 0 1 2; do python tests/test_app.py $(echo "$all" | awk -v g=$g 'NR%3==g{print "Logic."$1}') > "$T/$g" 2>&1 & done
python tests/test_app.py Real > "$T/3" 2>&1 & wait
grep -hE '\.\.\. ' "$T"/*; grep -hE '^(FAIL|ERROR|Ran|[A-Za-z]*Error:)|line [0-9]+, in test' "$T"/*
grep -qE '^FAILED|Traceback' "$T"/* && exit 1; echo "TOUT EST BON"
