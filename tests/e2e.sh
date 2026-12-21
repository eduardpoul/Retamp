#!/bin/zsh
# Сквозная проверка: служба Retamp на временной папке. Настоящие папки и настройки не трогаются:
# всё состояние службы лежит в $ROOT/home, данные — в $ROOT/data.
# Запуск: tests/e2e.sh [папка]   (по умолчанию ~/Library/Caches/Retamp-e2e, удаляется в конце)
set -u
cd "${0:A:h}/.."
BIN=${BIN:-$PWD/.build/release/Retamp}
ROOT=${1:-$HOME/Library/Caches/Retamp-e2e}
SETTLE=5
FAILS=0
ok()   { print "  ok   $1"; }
bad()  { print "  FAIL $1"; FAILS=$((FAILS+1)); }
check() { if eval "$1"; then ok "$2"; else bad "$2"; fi; }
compressed() { (( 0x$(stat -f %Xf "$1") & 0x20 )); }
sum() { shasum -a 256 "$1" | cut -c1-64; }
xa() { xattr -l "$1" 2>/dev/null; }
info() { "$BIN" info "$1"; }
ctype() { "$BIN" info "$1" | sed -nE 's/.*: compressed [^ ]+ \(([0-9]+)\).*/\1/p'; }   # тип decmpfs: 11/12 LZFSE, 13/14 LZBITMAP
cloneid() { "$BIN" info "$1" | sed -E 's/.*clone ([0-9]+)×([0-9]+).*/\1 \2/'; }
waitfor() {  # waitfor <секунд> <условие>
  local t=0
  while (( t < $1 )); do eval "$2" && return 0; sleep 1; t=$((t+1)); done
  return 1
}
gen() { python3 -I -c "import sys; n=int(sys.argv[2]); s=int(sys.argv[3]); open(sys.argv[1],'w').write(''.join(f'line {i} payload {(i*7919+s)%1000} retamp e2e\n' for i in range(n)))" "$1" "$2" "${3:-1}"; }

cleanup() {
  [[ -n ${DPID:-} ]] && kill $DPID 2>/dev/null
  [[ -n ${OPEN_PID:-} ]] && kill $OPEN_PID 2>/dev/null
  [[ -n ${MAP_PID:-} ]] && kill $MAP_PID 2>/dev/null
  chflags -R nouchg "$ROOT" 2>/dev/null
  [[ -z ${KEEP:-} ]] && { chmod -R u+w "$ROOT" 2>/dev/null; rm -rf "$ROOT"; }
}
trap cleanup EXIT

[[ -x $BIN ]] || { print "нет $BIN: swift build -c release"; exit 1; }
chflags -R nouchg "$ROOT" 2>/dev/null; chmod -R u+w "$ROOT" 2>/dev/null; rm -rf "$ROOT"
D=$ROOT/data
D2=$ROOT/data-old
mkdir -p $ROOT/home $D/sub $D/ro $ROOT/outside $D2

print "== подготовка $D"
gen $D/a.txt 50000
xattr -w com.apple.quarantine "0083;6765a1b2;Safari;8C1D2B3E-1111-2222-3333-444455556666" $D/a.txt
xattr -w user.e2e hello $D/a.txt
touch -t 202001021234.56 $D/a.txt
ln $D/a.txt $D/a-link.txt
gen $D/sub/b.json 80000 2
gen $D/ro/c.txt 30000 3; chmod 444 $D/ro/c.txt; chmod 555 $D/ro
head -c 2000000 /dev/urandom > $D/random.bin
gen $D/locked.txt 20000 4; chflags uchg $D/locked.txt
gen $D/open.txt 20000 5
gen $D/mapped.txt 20000 6
gen $D/fam1.txt 60000 7; cp -c $D/fam1.txt $D/fam2.txt; cp -c $D/fam1.txt $D/sub/fam3.txt
xattr -w com.apple.quarantine "0081;6765a1b2;Chrome;AAAAAAAA-1111-2222-3333-444455556666" $D/fam2.txt
gen $D/part1.txt 30000 8; cp -c $D/part1.txt $ROOT/outside/part2.txt
gen $D/.DS_Store 3000 9
mkdir -p $D/src/bin/Debug; gen $D/src/bin/Debug/app.json 20000 10; gen $D/store.db 20000 11
gen $D/tiny.txt 60 12
# Несжимаемые блоки внутри файла: 128 КиБ случайных данных, текст, 1000 случайных байт.
{ head -c 131072 /dev/urandom; cat $D/sub/b.json; head -c 1000 /dev/urandom; } > $D/mixed.bin
# Сжатый раньше LZFSE файл: смена алгоритма по умолчанию не должна его пересжать.
gen $D/was-lzfse.txt 40000 13; "$BIN" compress --lzfse $D/was-lzfse.txt
# Вторая папка — из старых настроек, без ключа algorithm: остаётся на LZFSE.
gen $D2/new.txt 40000 14; gen $D2/tiny.txt 60 15

sleep 600 < $D/open.txt & OPEN_PID=$!
python3 -I -c "import mmap,time,sys; f=open(sys.argv[1],'rb'); m=mmap.mmap(f.fileno(),0,prot=mmap.PROT_READ); f.close(); time.sleep(600)" $D/mapped.txt & MAP_PID=$!
sleep 0.5

typeset -A H X I M
for f in a.txt sub/b.json ro/c.txt fam1.txt fam2.txt sub/fam3.txt open.txt mapped.txt part1.txt tiny.txt mixed.bin was-lzfse.txt; do
  H[$f]=$(sum $D/$f); X[$f]=$(xa $D/$f); I[$f]=$(stat -f %i $D/$f); M[$f]=$(stat -f %Fm $D/$f)
done
WAS_CTIME=$(stat -f %Fc $D/was-lzfse.txt)
FAMDISK_BEFORE=$(du -k -c $D/fam1.txt | tail -1 | cut -f1)
# Файлы должны «отлежаться» SETTLE секунд, прежде чем служба их тронет.
sleep $SETTLE

"$BIN" add $D --home $ROOT/home --settle $SETTLE --rescan 0 --enable --ignore-battery --ignore-games
"$BIN" add $D2 --home $ROOT/home --settle $SETTLE --rescan 0 --enable
check 'grep -q "\"algorithm\" : \"lzbitmap\"" $ROOT/home/config.json' "новая папка в настройках — lzbitmap"
# Старые настройки: у первой папки lzvn (перейдёт на LZBITMAP), у второй алгоритма нет (останется LZFSE).
python3 -I -c "import json,sys; p=sys.argv[1]; c=json.load(open(p)); c['folders'][0]['algorithm']='lzvn'; del c['folders'][1]['algorithm']; json.dump(c,open(p,'w'))" $ROOT/home/config.json
"$BIN" daemon --home $ROOT/home > $ROOT/daemon.log 2>&1 & DPID=$!
print "== служба запущена (pid $DPID), ждём первый обход"
waitfor 120 "grep -q 'full check of $D:' $ROOT/daemon.log && grep -q 'full check of $D2:' $ROOT/daemon.log" || bad "первый обход не закончился за 120 с"
sleep 2

print "== после первого обхода"
check "compressed $D/a.txt" "a.txt сжат"
check '[[ $(stat -f %i $D/a.txt) == ${I[a.txt]} ]]' "a.txt тот же inode"
check '[[ $(stat -f %l $D/a.txt) == 2 ]]' "a.txt жёсткая ссылка цела"
check '[[ "$(xa $D/a.txt)" == "${X[a.txt]}" ]]' "a.txt xattrs (quarantine) без изменений"
check '[[ $(stat -f %Fm $D/a.txt) == ${M[a.txt]} ]]' "a.txt mtime без изменений"
check '[[ $(sum $D/a.txt) == ${H[a.txt]} ]]' "a.txt содержимое"
check '[[ $(ctype $D/a.txt) == 14 ]]' "a.txt сжат LZBITMAP (тип 14), хотя в старых настройках было lzvn"
check '[[ $(ctype $D/tiny.txt) == 13 && $(sum $D/tiny.txt) == ${H[tiny.txt]} ]]' "tiny.txt внутри атрибута (тип 13), содержимое"
check '[[ $(ctype $D/mixed.bin) == 14 && $(sum $D/mixed.bin) == ${H[mixed.bin]} ]]' "mixed.bin с несжимаемыми блоками, содержимое"
check '[[ $(ctype $D/was-lzfse.txt) == 12 && $(stat -f %Fc $D/was-lzfse.txt) == $WAS_CTIME ]]' "was-lzfse.txt остался LZFSE, файл не тронут"
check '[[ $(ctype $D2/new.txt) == 12 && $(ctype $D2/tiny.txt) == 11 ]]' "папка без алгоритма в настройках сжата LZFSE (типы 12 и 11)"
check "compressed $D/sub/b.json" "sub/b.json сжат"
check "compressed $D/ro/c.txt" "ro/c.txt (только чтение) сжат"
check '[[ $(stat -f %Lp $D/ro/c.txt) == 444 && $(stat -f %Lp $D/ro) == 555 ]]' "права ro/c.txt и папки ro вернулись"
check "! compressed $D/random.bin" "random.bin не сжат (несжимаемый)"
check "! compressed $D/locked.txt" "locked.txt не сжат (uchg)"
check "! compressed $D/open.txt" "open.txt не сжат (открыт)"
check "! compressed $D/mapped.txt" "mapped.txt не сжат (отображён в память)"
check "! compressed $D/.DS_Store" ".DS_Store не сжат (общее исключение: имя)"
check "! compressed $D/src/bin/Debug/app.json" "src/bin/… не сжат (общее исключение: папка bin)"
check "! compressed $D/store.db" "store.db не сжат (общее исключение: расширение)"
check "! compressed $D/part1.txt && ! compressed $ROOT/outside/part2.txt" "неполная семья клонов не тронута"
for f in fam1.txt fam2.txt sub/fam3.txt; do
  check "compressed $D/$f" "$f сжат"
  check '[[ "$(xa $D/$f)" == "${X[$f]}" ]]' "$f свои xattrs"
  check '[[ $(sum $D/$f) == ${H[$f]} ]]' "$f содержимое"
done
check '[[ "$(cloneid $D/fam1.txt)" == "$(cloneid $D/fam2.txt)" && "$(cloneid $D/fam1.txt)" == "$(cloneid $D/sub/fam3.txt)" && "$(cloneid $D/fam1.txt | cut -d" " -f2)" == 3 ]]' "семья клонов снова одна (refcnt 3)"
check '[[ $("$BIN" info $D/fam2.txt | sed -E "s/.*private ([0-9]+).*/\1/") == 0 ]]' "у клонов нет своих блоков (место не выросло)"
FAMDISK_AFTER=$(du -k -c $D/fam1.txt | tail -1 | cut -f1)
check '(( FAMDISK_AFTER < FAMDISK_BEFORE ))' "семья занимает меньше: ${FAMDISK_BEFORE} → ${FAMDISK_AFTER} КБ на копию"

print "== изменение сжатого файла"
echo "appended line" >> $D/a.txt
NEWSUM=$(sum $D/a.txt)
check "! compressed $D/a.txt" "после записи a.txt распакован системой"
T0=$(date +%s)
waitfor 60 "compressed $D/a.txt" && ok "a.txt сжат снова через $(( $(date +%s) - T0 )) с (пауза $SETTLE с)" || bad "a.txt не сжат снова за 60 с"
check '[[ $(sum $D/a.txt) == $NEWSUM && "$(xa $D/a.txt)" == "${X[a.txt]}" && $(stat -f %i $D/a.txt) == ${I[a.txt]} ]]' "новое содержимое, xattrs и inode на месте"
check '(( $(date +%s) - T0 >= SETTLE ))' "не раньше паузы"

print "== программы закрыли файлы"
kill $OPEN_PID $MAP_PID 2>/dev/null; OPEN_PID=; MAP_PID=
waitfor 120 "compressed $D/open.txt && compressed $D/mapped.txt" && ok "open.txt и mapped.txt сжаты после закрытия" || bad "open.txt/mapped.txt не сжаты за 120 с"
check '[[ $(sum $D/open.txt) == ${H[open.txt]} && $(sum $D/mapped.txt) == ${H[mapped.txt]} ]]' "их содержимое"

print "== память службы"
FP=$(footprint -p $DPID 2>/dev/null | grep -m1 -E "Footprint|footprint" )
print "  $FP"
RSS=$(ps -o rss= -p $DPID); print "  RSS $(( RSS / 1024 )) МБ"

print "== изменение, пока служба не работает"
kill -TERM $DPID; wait $DPID 2>/dev/null; DPID=
echo "offline change" >> $D/sub/b.json
# Правила поменялись, пока служба не работала (как при обновлении Retamp).
python3 -I -c "import json,sys; p=sys.argv[1]; c=json.load(open(p)); c['folders'][0]['excludes']['extensions'].append('zzz'); json.dump(c,open(p,'w'))" $ROOT/home/config.json
check "! compressed $D/sub/b.json" "b.json распакован"
"$BIN" daemon --home $ROOT/home >> $ROOT/daemon.log 2>&1 & DPID=$!
waitfor 60 "compressed $D/sub/b.json" && ok "b.json сжат после перезапуска (FSEvents дослал изменение)" || bad "b.json не сжат после перезапуска"

waitfor 30 "grep -q 'rules changed, checking again' $ROOT/daemon.log" && ok "новые правила подхвачены обходом после запуска" || bad "после смены правил нет обхода"
print "== остановка"
kill -TERM $DPID; wait $DPID 2>/dev/null; DPID=
check '[[ -z "$(ls -A $ROOT/home/work 2>/dev/null)" ]]' "рабочая папка с клон-копиями пуста"
check '! grep -q "error:" $ROOT/daemon.log' "в журнале нет ошибок"
"$BIN" status --home $ROOT/home
print "== язык"
check '"$BIN" status --home $ROOT/home | grep -q "compressed, .* saved; skipped:"' "по умолчанию английский"
python3 -I -c "import json,sys; p=sys.argv[1]; c=json.load(open(p)); c['language']='ru'; json.dump(c,open(p,'w'))" $ROOT/home/config.json
check '"$BIN" status --home $ROOT/home | grep -q "сжато .*, сэкономлено .*; пропущено:"' "русский — если выбран в настройках"

print
if (( FAILS == 0 )); then print "e2e ok"; else print "e2e: ошибок $FAILS (журнал службы: $ROOT/daemon.log, KEEP=1 оставляет папку)"; fi
exit $(( FAILS > 0 ))
