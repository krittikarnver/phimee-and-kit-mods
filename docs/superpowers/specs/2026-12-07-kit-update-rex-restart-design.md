# kit-update: `/kit-update:restart` ใน Rex — design

> 7 ธ.ค. 2569 · สถานะ: กิตอนุมัติ (7 ธ.ค. 2569 14:09)
> ส่วนที่ไม่ได้เขียนไว้ที่นี่ให้ทำตาม [restart design](2026-10-22-kit-update-restart-design.md) และ [herdr-core design](2026-11-05-kit-update-herdr-core-design.md) ทั้งหมด ได้แก่ลำดับขั้นของ worker, lock, คำขอ handoff และการอ่านคำตอบ

## ทำไม

กิตกำลังลองใช้ Rex แทน herdr รอบ reload (0.4.0) ทำให้ `/kit-update:reload` ส่งไปถึง Claude ใน Rex แล้ว แต่ restart ยังดูแค่ tmux กับ herdr-core อยู่ Claude ใน Rex เลยไม่ถูก restart และถ้าสั่งจาก Rex, worker จะไปเปิดใน herdr-core (ถ้ายังวิ่งอยู่) หรือไปเปิด tmux server ใหม่ที่ไม่ขึ้นในแอปไหนเลย

## เป้าหมาย

- restart ครอบคลุม Claude ใน pane ของ Rex บนเครื่องนี้ โดยใช้กฎความปลอดภัยชุดเดียวกับ tmux และ herdr-core
- ถ้าสั่งจาก pane ของ Rex ให้ worker เปิดเป็นแท็บใหม่ใน Rex session เดียวกัน
- tmux กับ herdr-core ทำงานเหมือนเดิมทุกอย่าง

## ไม่ทำ

- Rex บนเครื่องอื่น (`rex -S`)
- Claude ที่เป็นโปรแกรมของ pane เอง (เช่นเปิดด้วย `rex run claude`) จะไม่มี shell ให้พิมพ์คำสั่งเปิดใหม่ ให้ข้ามพร้อมบอกเหตุผล
- ข้อเล็กที่ค้างจากรอบ reload (`--timeout`, Claude ที่ติดตั้งผ่าน npm ฯลฯ) แยกไปทำอีกรอบ
- `program_resume_records` (คำสั่ง `--resume` ที่ Rex เก็บไว้) ไม่ได้ใช้ เพราะ restart ต้องการ context ใหม่ที่มี handoff ไม่ใช่การ resume

## สิ่งที่ต้องไม่เกิดเด็ดขาด

- เปิด Rex server ที่ยังไม่ได้เปิด ทุกคำสั่ง `rex` ต้องผ่าน `rex_call` ซึ่งใส่ `--autostart=false` ไว้แล้ว
- พิมพ์เข้า session ที่กำลังทำงาน มีคำถามค้าง มีข้อความที่ผู้ใช้พิมพ์ค้าง หรืออ่านหน้าจอไม่ได้
- worker ตายตาม session ที่สั่ง
- ปิดหรือ kill pane, แท็บ หรือ session ของ Rex ที่ไม่ได้เปิดเอง worker ก็ไม่ปิดแท็บของตัวเองด้วย

## ทางที่พิจารณา: worker อยู่ที่ไหนเมื่อสั่งจาก Rex

1. **เลือกทางนี้: แท็บใหม่ใน Rex session ที่สั่ง** (`rex run --focus=false --keep-open`) เห็นได้ในแอป ปิดแท็บเท่ากับหยุด worker และเมื่อทำเสร็จแท็บยังค้างไว้ให้อ่าน Summary
2. ไม่แตะ worker ปล่อยให้ไปเปิดใน herdr-core หรือ tmux เหมือนเดิม โค้ดน้อยที่สุด แต่ดู worker ได้ทางเดียวคือ `hc attach` และถ้าปิด herdr-core ไป worker จะไปเปิด tmux server ที่มองไม่เห็น
3. Rex session ใหม่ชื่อ kit-update แยกออกจากงานชัดเจน แต่จะมี session โผล่เพิ่มใน sidebar ทุกครั้งที่สั่ง

พี่หมีสองเป็นคนเลือกข้อ 1 กิตบอกให้ลุยต่อ แต่ไม่ได้เลือกข้อเอง

## ข้อเท็จจริงที่ลองแล้ว

ลองเมื่อ 7 ธ.ค. 2569 กับ Rex 1.0.1 และ Claude Code 2.1.337 ใน Rex session ทดลองที่เปิดเองแล้วปิดทิ้ง

1. ใน pane ที่ `rex new` เปิด `child` คือ `/usr/bin/login` ส่วน shell คือ `-zsh` ที่เป็นลูกของ login และ Claude ที่พิมพ์เปิดเป็นลูกของ zsh (`shell_ok` ผ่าน) `block call process` ให้ `foreground.pid` เป็น pid ของ Claude
2. ส่ง REQUEST ตัวจริง (1,748 byte) ด้วย `rex send` ตามด้วย `send-key enter` ข้อความเข้า transcript เป็นข้อความเดียว และ `answer_state` ตัวเดิมอ่านได้ `handoff`
3. หลัง `/exit` Claude หายไปในราว 2 วินาที `foreground` กลับเป็น zsh `proc_foreground` ของ shell เป็นจริง และ `program_status` ไม่มี record เหลือ
4. พิมพ์ `claude --name X "$(cat F)"` ลง shell เดิมผ่าน `rex send` แล้ว Claude ใหม่ขึ้นภายใน 2 วินาทีในฐานะลูกของ shell เดิม ข้อความแรกตรงกับไฟล์ (ภาษาไทย, `"`, `$HOME`, backtick, `\`)
5. `rex run -s S --focus=false --keep-open --label L -c D -- bash ...` เปิดแท็บ (window) ใหม่ใน session S โดยไม่แย่ง focus process นี้มี rex server เป็นพ่อ (ไม่ใช่ session ที่สั่ง) ได้ `REX_BLOCK` ของตัวเอง และใช้ env ของ login shell (PATH มี mise และมี LANG)
6. Ctrl-C (`\003`) ในแท็บนั้นทำให้ worker ได้ INT ส่วนการปิดแท็บ (`rex window close`) ทำให้ได้ HUP เหมือน tmux และ herdr-core
7. block ที่ไม่มีแล้ว: `block call` และ `capture` exit 3 (`block target ... not found`) ส่วนตอนไม่มี server จะ exit 4
8. ใช้ block id แทน session ได้ (`-s <block id> -b <block id>`) ใน state จึงเก็บแค่ block id ก็พอ
9. ฝั่ง server ของ Rex ไม่มีโหมด scroll ที่ดักปุ่มแบบ copy mode ของ tmux (`modes` กับ `actions` ไม่มี) การ scroll เกิดที่แอป ส่วน `rex send` เขียนเข้า terminal โดยตรง ข้อนี้อนุมานเอา ยังไม่ได้ลองเลื่อนจอจริง

## Design

### `restart-all.sh` (snapshot)

- ถือว่า Rex เปิดอยู่เมื่อ `rex_call ls --json` สำเร็จ จากนั้นไล่ทุก session ไปทุก block ที่เป็น terminal แล้วเรียก `block call process` แบบเดียวกับ reload
- นับเฉพาะ pane ที่ชื่อ process ด้านหน้าเป็นเลข version หรือ `claude` pane อื่นไม่ต้อง list รวมถึง pane ที่มี tmux client อยู่หน้า เพราะฝั่ง tmux ดูแลเองอยู่แล้ว
- ข้ามพร้อมบอกเหตุผลเมื่อ process ด้านหน้าไม่ใช่ Claude Code ของ config นี้ (`is_claude`), เมื่อ Claude เป็นโปรแกรมของ pane เอง (`child.pid` เท่ากับ pid ของ Claude), เมื่อ shell ที่เป็นพ่อไม่ใช่ bash หรือ zsh แบบ interactive (`shell_ok`) และเมื่อ Rex ไม่ตอบ
- แถว state ใช้ MUX `rex`, PANE_ID เป็น block id, LABEL เป็น label ของ Rex session และ SHELL_PID เป็น ppid ของ Claude ส่วนที่เหลือผ่าน `add` ตัวเดิม (kind, sessionId, teammate, session ที่สั่ง)
- ชื่อที่แสดงเป็น `<name> (rex <label> <block id 6 ตัวท้าย>)` ให้เข้าชุดกับ reload
- เลือกที่เปิด worker ตามลำดับนี้: ถ้าอยู่ใน tmux ใช้ tmux, ถ้าสั่งจาก pane ของ Rex (มี `REX_BLOCK` และ Rex เปิดอยู่) ใช้ Rex, ถ้า herdr-core เปิดอยู่ใช้ herdr-core, นอกนั้นใช้ tmux
- worker ของ Rex เปิดด้วย `rex_call run -s "$REX_BLOCK" --focus=false --keep-open --label kit-update-restart-<HHMMSS> -c "$KU_DIR" -- env <PATH, LANG, LC_*, TMUX_TMPDIR> bash restart-worker.sh <state>` ผ่าน `run_detached` ต้องส่ง env เองเหมือน hc เพราะ `rex run` ใช้ env ของ login shell ไม่ใช่ของ session ที่สั่ง และไม่ต้องวนหาชื่อที่ไม่ซ้ำ เพราะ label ใน Rex ซ้ำกันได้
- รายงาน: `Worker: kit-update-restart-HHMMSS (a tab in Rex session <label> · stop: Ctrl-C there, or close the tab)`
- ข้อความตอนไม่มี server เปลี่ยนเป็น `No tmux, herdr-core or Rex server`

### `restart-worker.sh`

- owner ใน lock ใช้ `REX_BLOCK` ของแท็บ worker
- เพิ่ม `rex_term B` คู่กับ `hc_term` โดยเรียก `block call program_status` ถ้า exit 0 ถือว่า live และส่ง status word จาก root record ออกมา, exit 3 ถือว่า gone, นอกนั้นถือว่าไม่รู้ ("Rex does not answer") ซึ่งไม่ได้แปลว่า pane หายไป
- `identity_ok`, `pane_sendable` (ผ่าน `rex_state`), `not_scrolled` (คืน 0 เหมือน hc) และการเช็ก gone ตอน relaunch ใช้ `rex_term`
- การส่ง request, `/exit` และคำสั่งเปิดใหม่ใช้ `rex_call send -s B -b B TEXT` แล้วกด `send-key enter` เฉพาะเมื่อ send สำเร็จ ทั้งสองคำสั่งผ่าน `run_detached`
- ส่วนอื่นทำแบบ hc: ไม่มี respawn-pane และ remain-on-exit, รอให้ shell กลับมาอยู่หน้าไม่เกิน 10 วินาทีแล้วจึงพิมพ์คำสั่ง และ `new_claude` ดูจากลูกของ shell

### test, เอกสาร, version

- `restart-all.test.sh` เพิ่ม rex ปลอม (`KIT_UPDATE_REX_BIN`) และเคสของแต่ละกฎด้านบน ทั้งฝั่ง snapshot และ worker (ส่งข้อความ, pane หาย, Rex ไม่ตอบ, worker ที่เปิดใน Rex)
- `plugin.json` ขึ้นจาก 0.4.0 เป็น 0.5.0 พร้อมแก้คำอธิบาย และแก้ `marketplace.json`, `commands/restart.md`, README ส่วน restart, บรรทัด test ใน `CLAUDE.md`
- เว็บ: ประโยคของ restart ใน `Tools.astro` ไม่ได้ระบุ multiplexer จึงไม่ต้องแก้ ให้ builder เช็กซ้ำอีกครั้ง

## ปล่อยให้ builder ตัดสินใจ

- จะเปลี่ยนชื่อ `HC_STATUS` ให้ใช้ร่วมกับ Rex หรือแยกตัวแปรใหม่
- จะวาง helper ส่งข้อความและ `rex_term` ไว้ใน `pane-lib.sh` หรือ `restart-lib.sh`
- ความเสี่ยงที่รู้อยู่แล้ว: ถ้า send ผ่านแต่ send-key ล้ม ข้อความจะค้างอยู่ในช่องพิมพ์ เหมือนรอบ reload worker จะจบ pane นั้นด้วย `request not submitted` หลัง 30 วินาที
