--[[
  tukonya_render_settings.lua  （TUKONYA RENDER / Phase 1）
  ===========================================================================
  設定の「型」。reaper.* を一切呼ばないので、REAPERの外（素のLua）でも動く。
  窓（Phase 2）も、無人試験も、ここで作った表を書き出し処理へ渡す。

  タブ（tab）は3つ:
    "mix2"    … 2mix Render     （旧 TUKO_2Stage_HW_Master_Render）
    "preview" … 2mix Preview    （旧 TUKO_2Stage_Preview_Render）
    "para"    … Para + 2mix     （旧 TUKONYA_MasterParaRender）
    "hwprint" … Hardware Print  （旧 TUKO_VoComp_Render）
    "mastering" … Mastering    （48/24 の曲別WAV と DDP。計画書/計画書_mastering.md）

  使い方:
    local S = dofile(".../tukonya_render_settings.lua")
    local t, warns = S.merge("mix2", { MASTER_BITS = 16 })
    local ok, err  = S.validate(t)
    local text     = S.serialize(t)
    local t2, err2 = S.deserialize(text)
  ===========================================================================
--]]

local M = { VERSION = "0.1.0" }

M.TABS = { "mix2", "preview", "para", "hwprint", "mastering" }

-- ===========================================================================
-- 書き出し形式（RENDER_FORMAT / RENDER_FORMAT2）の組み立て
-- ===========================================================================
local B64CHARS = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local function b64encode(s)
  local out = {}
  for i = 1, #s, 3 do
    local a, b, c = s:byte(i), s:byte(i + 1), s:byte(i + 2)
    local v = a * 65536 + (b or 0) * 256 + (c or 0)
    local t = {}
    for k = 1, 4 do
      local x = ((v >> (24 - k * 6)) & 63) + 1
      t[k] = B64CHARS:sub(x, x)
    end
    if not b then t[3], t[4] = "=", "="
    elseif not c then t[4] = "=" end
    out[#out + 1] = table.concat(t)
  end
  return table.concat(out)
end

-- WAVの RENDER_FORMAT（"evaw" ＋ 形式の1バイト ＋ 0x00 0x00 の7バイトをbase64にしたもの）。
-- 形式の1バイトは、2026-09-21 に MacBook Pro（REAPER 7.80）で0〜255まで総当たりし、
-- 出来たWAVの fmt チャンクを読み戻して確かめた（docs/phase2_notes.md の表）。記憶では決めていない。
-- 並びは REAPER の書き出し画面のビット深度の並びと同じ。
M.WAV_FORMATS = {
  { key = "pcm8",    label = "8 bit PCM",       byte = 0x08 },
  { key = "pcm16",   label = "16 bit PCM",      byte = 0x10 },
  { key = "pcm24",   label = "24 bit PCM",      byte = 0x18 },
  { key = "pcm32",   label = "32 bit PCM",      byte = 0x21 },
  { key = "fp32",    label = "32 bit FP",       byte = 0x20 },
  { key = "fp64",    label = "64 bit FP",       byte = 0x40 },
  { key = "adpcm4",  label = "4 bit IMA ADPCM", byte = 0x04 },
  { key = "cadpcm2", label = "2 bit cADPCM",    byte = 0x02 },
  { key = "ulaw8",   label = "8 bit u-Law",     byte = 0x0E },
}

-- 昔の書き方（数字）との対応。数字の 32 は **32 bit FP**（実機で確認済み）。
M.WAV_LEGACY = { [8] = "pcm8", [16] = "pcm16", [24] = "pcm24", [32] = "fp32", [64] = "fp64" }

local BY_KEY = {}
for _, f in ipairs(M.WAV_FORMATS) do BY_KEY[f.key] = f end
M.WAV_BY_KEY = BY_KEY

function M.wav_format_key(spec)
  if type(spec) == "number" then return M.WAV_LEGACY[spec] end
  if type(spec) == "string" and BY_KEY[spec] then return spec end
  return nil
end

function M.wav_format_label(spec)
  local k = M.wav_format_key(spec)
  return k and BY_KEY[k].label or tostring(spec)
end

function M.wav_format_b64(spec)
  local k = M.wav_format_key(spec)
  if not k then error("知らないビット深度です: " .. tostring(spec)) end
  return b64encode("evaw" .. string.char(BY_KEY[k].byte) .. "\0\0")
end

assert(M.wav_format_b64(24) == "ZXZhdxgAAA==", "24bitのRENDER_FORMATが既知の値と違う")
assert(M.wav_format_b64(64) == "ZXZhd0AAAA==", "64bitのRENDER_FORMATが既知の値と違う")
assert(M.wav_format_b64(32) == "ZXZhdyAAAA==", "32bitのRENDER_FORMATが既知の値と違う")
assert(M.wav_format_b64("pcm24") == M.wav_format_b64(24), "pcm24 と 24 が食い違う")
assert(M.wav_format_b64("fp64") == M.wav_format_b64(64), "fp64 と 64 が食い違う")
assert(M.wav_format_b64("fp32") == M.wav_format_b64(32), "fp32 と 32 が食い違う")

-- 副形式AAC（macOS専用のエンコーダ）。旧3本が使っていた値をそのまま写した。
M.AAC_FORMAT2 = "RlZBWAMAAAAAAAAAAAgAAAAAAADAAAAAgAcAADgEAAAAAPBBAQAAAF8AAAAAAA=="
-- 副形式MP3。4文字のsink IDは「その形式の既定設定」を意味する（API資料 RENDER_FORMAT2）
M.MP3_FORMAT2 = "l3pm"

-- DDP の RENDER_FORMAT。4文字の形式名 "ddp " を逆順にした " pdd" の base64。
-- 2026-09-23 に MacBook Pro（REAPER 7.80）で確かめた（tests/mastering_rig/phase1/PHASE1_RESULTS.md E1）。
-- 逆順にしない "ddp " や "ZGRwIA==" は、読み戻しは一致するのに黙って普通のWAVになる。
M.DDP_FORMAT = "IHBkZA=="

function M.format2_string(kind)
  if kind == "aac" then return M.AAC_FORMAT2 end
  if kind == "mp3" then return M.MP3_FORMAT2 end
  return ""
end

function M.format2_ext(kind)
  if kind == "aac" then return ".m4a" end
  if kind == "mp3" then return ".mp3" end
  return nil
end

-- ===========================================================================
-- Mastering の出力の一覧（v2.5.0）
-- ===========================================================================
--   文字列: 「形式|サンプルレート|ビット深度|ディザー|フォルダ名」を「;」でつなぐ。
--     例: "wav|48000|pcm24|track24|48-24;ddp|||track16|DDP;aac||||AAC"
--   行の表: { fmt = "wav", srate = 48000, bits = "pcm24", dither = "track24", folder = "48-24" }
--   DDP は 44.1kHz/16bit 固定（サンプルレートとビット深度は空）。AAC/MP3 はディザーを持たない。
M.OUTPUT_FORMATS = {
  { key = "wav", label = "WAV" },
  { key = "ddp", label = "DDP" },
  { key = "aac", label = "AAC（.m4a）" },
  { key = "mp3", label = "MP3（.mp3）" },
}
local OUT_FMT = { wav = true, ddp = true, aac = true, mp3 = true }
local OUT_DITHER = { track24 = true, track16 = true, reaper = true, none = true }
M.OUTPUT_DITHER_LABELS = {
  track24 = "24bit Ditherトラック", track16 = "16bit Ditherトラック",
  reaper = "REAPERのディザー", none = "なし",
}
-- フォルダ名に使えない文字（区切りの | ; と、パスや REAPER のワイルドカードになるもの）
local BAD_FOLDER = '[|;/\\:%*%?"<>%$]'

-- ディザーを掛けられるビット深度か（整数の PCM だけ。浮動小数点には掛けない）
function M.bits_is_fixed(bits)
  local k = M.wav_format_key(bits)
  return k ~= nil and k:sub(1, 3) == "pcm"
end

-- ビット深度に合う既定のディザー
function M.default_dither(row)
  if row.fmt == "ddp" then return "track16" end
  if row.fmt ~= "wav" then return "none" end
  local k = M.wav_format_key(row.bits)
  if not M.bits_is_fixed(k) then return "none" end
  if k == "pcm16" or k == "pcm8" then return "track16" end
  return "track24"
end

-- ===========================================================================
-- 2mix Render / 2mix Preview / Para + 2mix のディザーの置き場（v2.8.0）
-- ===========================================================================
-- 2mix のビット深度（MASTER_BITS）で、ディザーを載せたトラックを選ぶ。
--   24 bit PCM → "d24"（『24bit Dither』トラック）/ 16 bit PCM → "d16"（『16bit Dither』トラック）
--   それ以外 → nil（32/64 bit float はディザー版そのものを出さない。8/32 bit PCM などは新しい置き場が無い）
function M.dither_host_kind(bits)
  local k = M.wav_format_key(bits)
  if k == "pcm24" then return "d24" end
  if k == "pcm16" then return "d16" end
  return nil
end

-- 32/64 bit float か（ディザーを掛ける意味が無いので、どの方式でもディザー版を出さない）
function M.bits_is_float(bits)
  local k = M.wav_format_key(bits)
  return k == "fp32" or k == "fp64"
end

-- ディザーの道を決める（REAPER を呼ばない）。
--   mode       … DITHER_MODE（"track" / "reaper" / "none"）
--   bits       … MASTER_BITS
--   has_host   … ビット深度に合う『24bit Dither』／『16bit Dither』トラックがあるか
--   has_legacy … 旧方式の『Dither』フォルダ（DITHER_TRACK_NAME と完全一致）があるか
-- 戻り値: "float" / "none" / "reaper" / "host" / "legacy" / "missing"
--   ディザー版（Pass D）を出すのは "reaper" / "host" / "legacy" のときだけ。
function M.dither_plan(mode, bits, has_host, has_legacy)
  if M.bits_is_float(bits) then return "float" end
  if mode == "none" then return "none" end
  if mode == "reaper" then return "reaper" end
  if has_host and M.dither_host_kind(bits) then return "host" end
  if has_legacy then return "legacy" end
  return "missing"
end
function M.plan_makes_pass_d(plan)
  return plan == "reaper" or plan == "host" or plan == "legacy"
end

local BITS_WORD = { pcm8 = "8", pcm16 = "16", pcm24 = "24", pcm32 = "32", fp32 = "32f", fp64 = "64f" }
local function srate_word(sr)
  sr = tonumber(sr) or 0
  local k = sr / 1000
  if k == math.floor(k) then return ("%d"):format(k) end
  local s = ("%.1f"):format(k)
  if tonumber(s) == k then return s end
  return (("%.3f"):format(k):gsub("0+$", ""))
end

-- 自動のフォルダ名。WAV は「48-24」「44.1-16」「48-32f」、DDP は「DDP」、AAC/MP3 は「AAC」「MP3」
function M.auto_folder(row)
  if row.fmt == "wav" then
    local k = M.wav_format_key(row.bits) or tostring(row.bits)
    return srate_word(row.srate) .. "-" .. (BITS_WORD[k] or k)
  end
  return tostring(row.fmt or ""):upper()
end

-- 文字列 → 行の表（検証なし。窓が描くときに使う）。空の欄は nil ではなく "" のまま。
function M.split_outputs(str)
  local rows = {}
  if type(str) ~= "string" then return rows end
  for ent in (str .. ";"):gmatch("([^;]*);") do
    if ent:match("%S") then
      local f = {}
      for x in (ent .. "|"):gmatch("([^|]*)|") do f[#f + 1] = (x:gsub("^%s+", ""):gsub("%s+$", "")) end
      local row = { fmt = (f[1] or ""):lower(), srate = tonumber(f[2] or "") or (f[2] or ""),
                    bits = f[3] or "", dither = f[4] or "", folder = f[5] or "", nfields = #f }
      if #f >= 6 then row.name = f[6] end   -- v2.11.0: 2mix の一覧だけが持つ 6 つ目の欄（ファイル名）
      rows[#rows + 1] = row
    end
  end
  return rows
end

-- 行の表 → 文字列
function M.serialize_outputs(rows)
  local out = {}
  for _, r in ipairs(rows or {}) do
    local sr, bits = "", ""
    if r.fmt == "wav" then sr = tostring(math.floor(tonumber(r.srate) or 0)); bits = tostring(r.bits or "") end
    local d = r.dither or ""
    if r.fmt == "aac" or r.fmt == "mp3" then d = "" end
    out[#out + 1] = table.concat({ r.fmt or "", sr, bits, d, (tostring(r.folder or ""):gsub("[|;]", "_")) }, "|")
  end
  return table.concat(out, ";")
end

-- 文字列 → 検証済みの行の表。戻り値: rows / nil, 理由（日本語）
function M.parse_outputs(str)
  if type(str) ~= "string" then return nil, "文字ではありません" end
  local rows = M.split_outputs(str)
  if #rows == 0 then return nil, "出力が1つもありません。「出力を追加」で1つ以上足してください" end
  local seen, nddp = {}, 0
  for i, r in ipairs(rows) do
    local where = ("%d 行目"):format(i)
    if r.nfields ~= 5 then return nil, ("%s の欄の数が違います（5 つ必要: %d）"):format(where, r.nfields) end
    if not OUT_FMT[r.fmt] then return nil, ("%s の形式が分かりません（%s）"):format(where, r.fmt) end
    if r.fmt == "wav" then
      local sr = tonumber(r.srate)
      if not sr or sr <= 0 or sr ~= math.floor(sr) or sr > 768000 then
        return nil, ("%s のサンプルレートが正しくありません（%s）"):format(where, tostring(r.srate))
      end
      r.srate = sr
      local k = M.wav_format_key(r.bits) or M.wav_format_key(tonumber(r.bits))
      if not k then return nil, ("%s のビット深度が分かりません（%s）"):format(where, tostring(r.bits)) end
      r.bits = k
      if r.dither == "" then r.dither = M.default_dither(r) end
      if not OUT_DITHER[r.dither] then return nil, ("%s のディザーが分かりません（%s）"):format(where, r.dither) end
      if not M.bits_is_fixed(k) then r.dither = "none" end   -- 浮動小数点にはディザーを掛けない
    else
      if tostring(r.srate) ~= "" or r.bits ~= "" then
        return nil, ("%s: %s はサンプルレートとビット深度を持ちません"):format(where, r.fmt:upper())
      end
      r.srate, r.bits = nil, nil
      if r.fmt == "ddp" then
        nddp = nddp + 1
        if nddp > 1 then return nil, "DDP は1つまでです" end
        if r.dither == "" then r.dither = "track16" end
        if r.dither ~= "track16" and r.dither ~= "reaper" and r.dither ~= "none" then
          return nil, ("%s: DDP のディザーは 16bit Ditherトラック / REAPERのディザー / なし のどれかです（%s）"):format(where, r.dither)
        end
      else
        if r.dither ~= "" and r.dither ~= "none" then
          return nil, ("%s: %s にはディザーを掛けられません（%s）"):format(where, r.fmt:upper(), r.dither)
        end
        r.dither = "none"
      end
    end
    if r.folder == "" then return nil, ("%s のフォルダ名が空です"):format(where) end
    if r.folder:find(BAD_FOLDER) or r.folder == "." or r.folder == ".." then
      return nil, ("%s のフォルダ名「%s」に使えない文字があります（| ; / \\ : * ? \" < > $）"):format(where, r.folder)
    end
    local lk = r.folder:lower()
    if seen[lk] then
      return nil, ("フォルダ名「%s」が %d 行目と %d 行目で重なっています"):format(r.folder, seen[lk], i)
    end
    seen[lk] = i
    r.nfields = nil
  end
  return rows
end

-- 出力の一覧に DDP があるか（窓の表示の切り替え用。壊れた文字列でも落ちない）
function M.outputs_have(str, fmt)
  for _, r in ipairs(M.split_outputs(str)) do if r.fmt == fmt then return true end end
  return false
end

-- v2.4.0 までの記憶（OUT_WAV / OUT_DDP / DITHER_WAV / DITHER_DDP / WAV_SRATE / WAV_BITS / WAV_SUBDIR /
-- DDP_SUBDIR）を OUTPUTS に直す。OUTPUTS が既にあれば古い項目を捨てるだけ。t は書き換える。
M.MASTERING_OLD_KEYS = { "OUT_WAV", "OUT_DDP", "DITHER_WAV", "DITHER_DDP", "WAV_SRATE", "WAV_BITS",
                         "WAV_SUBDIR", "DDP_SUBDIR" }
function M.migrate_mastering(t)
  if type(t) ~= "table" then return t end
  local any = false
  for _, k in ipairs(M.MASTERING_OLD_KEYS) do if t[k] ~= nil then any = true end end
  if not any then return t end
  if t.OUTPUTS == nil then
    local rows = {}
    if t.OUT_WAV ~= false then
      local sr = tonumber(t.WAV_SRATE) or 48000
      if sr <= 0 then sr = 48000 end
      local bits = M.wav_format_key(t.WAV_BITS == nil and 24 or t.WAV_BITS) or "pcm24"
      local r = { fmt = "wav", srate = sr, bits = bits }
      local d = t.DITHER_WAV or "track"
      r.dither = (d == "track") and "track24" or ((d == "reaper") and "reaper" or "none")
      if not M.bits_is_fixed(bits) then r.dither = "none" end
      local sub = t.WAV_SUBDIR
      r.folder = (type(sub) == "string" and sub ~= "" and not sub:find(BAD_FOLDER)) and sub or M.auto_folder(r)
      rows[#rows + 1] = r
    end
    if t.OUT_DDP ~= false then
      local d = t.DITHER_DDP or "track"
      local r = { fmt = "ddp", dither = (d == "track") and "track16" or ((d == "reaper") and "reaper" or "none") }
      local sub = t.DDP_SUBDIR
      r.folder = (type(sub) == "string" and sub ~= "" and not sub:find(BAD_FOLDER)) and sub or "DDP"
      if #rows > 0 and r.folder:lower() == rows[1].folder:lower() then r.folder = "DDP" end
      rows[#rows + 1] = r
    end
    if #rows > 0 then t.OUTPUTS = M.serialize_outputs(rows) end
  end
  for _, k in ipairs(M.MASTERING_OLD_KEYS) do t[k] = nil end
  return t
end

-- ===========================================================================
-- v2.11.0: 2mix Render / 2mix Preview の出力の一覧（OUTPUTS_2MIX）
-- ===========================================================================
--   文字列: 「形式|サンプルレート|ビット深度|ディザー||名前」（6 つの欄。5 つ目は Mastering のフォルダ名の欄で、常に空）
--   名前 … 2mix Render はファイル名のパターンそのもの（PAT_NODITHER と同じ書き方）。
--          2mix Preview は版の名前（PREVIEW_PATTERN / DEFAULT_PATTERN）の後ろに付ける文字（空でよい）。
--   サンプルレート 0 は「プロジェクトと同じ」。DDP は無い。
--   空の文字列 ＝ 今までどおり（MASTER_BITS・SRATE・FORMAT2・DITHER_MODE・PAT_* から決まる組。下の legacy_rows_2mix）。
M.OUT2_EXT = { wav = ".wav", aac = ".m4a", mp3 = ".mp3" }

function M.serialize_outputs_2mix(rows)
  local out = {}
  for _, r in ipairs(rows or {}) do
    local sr, bits, d = "", "", ""
    if r.fmt == "wav" then
      sr = tostring(math.floor(tonumber(r.srate) or 0)); bits = tostring(r.bits or ""); d = tostring(r.dither or "")
    end
    out[#out + 1] = table.concat({ r.fmt or "", sr, bits, d, "", (tostring(r.name or ""):gsub("[|;]", "_")) }, "|")
  end
  return table.concat(out, ";")
end

-- 文字列 → 検証済みの行の表。tab … "mix2" / "preview"。戻り値: rows / nil, 理由（日本語）
function M.parse_outputs_2mix(str, tab)
  if type(str) ~= "string" then return nil, "文字ではありません" end
  local rows = M.split_outputs(str)
  if #rows == 0 then return nil, "出力が1つもありません。「出力を追加」で1つ以上足してください" end
  local seen = {}
  for i, r in ipairs(rows) do
    local where = ("%d 行目"):format(i)
    if r.nfields ~= 6 then return nil, ("%s の欄の数が違います（6 つ必要: %d）"):format(where, r.nfields) end
    if r.fmt == "ddp" then return nil, ("%s: DDP は Mastering だけで使えます"):format(where) end
    if not M.OUT2_EXT[r.fmt] then return nil, ("%s の形式が分かりません（%s）"):format(where, r.fmt) end
    if r.folder ~= "" then return nil, ("%s の 5 つ目の欄は空にしてください"):format(where) end
    if r.fmt == "wav" then
      local sr = tonumber(r.srate)
      if not sr or sr < 0 or sr ~= math.floor(sr) or sr > 768000 then
        return nil, ("%s のサンプルレートが正しくありません（%s）"):format(where, tostring(r.srate))
      end
      r.srate = sr
      local k = M.wav_format_key(r.bits) or M.wav_format_key(tonumber(r.bits))
      if not k then return nil, ("%s のビット深度が分かりません（%s）"):format(where, tostring(r.bits)) end
      r.bits = k
      if r.dither == "" then r.dither = "none" end
      if not OUT_DITHER[r.dither] then return nil, ("%s のディザーが分かりません（%s）"):format(where, r.dither) end
      if not M.bits_is_fixed(k) then r.dither = "none" end
    else
      if tostring(r.srate) ~= "" or r.bits ~= "" then
        return nil, ("%s: %s はサンプルレートとビット深度を持ちません"):format(where, r.fmt:upper())
      end
      if r.dither ~= "" and r.dither ~= "none" then
        return nil, ("%s: %s にはディザーを掛けられません（%s）"):format(where, r.fmt:upper(), r.dither)
      end
      r.srate, r.bits, r.dither = nil, nil, "none"
    end
    local name = r.name or ""
    if tab == "preview" then
      if name:find("[/\\]") then return nil, ("%s の名前の後ろに / や \\ は使えません"):format(where) end
    else
      if not name:match("%S") then return nil, ("%s のファイル名が空です"):format(where) end
      if name:match("[/\\]%s*$") then return nil, ("%s のファイル名が / で終わっています"):format(where) end
    end
    local key = name:lower() .. M.OUT2_EXT[r.fmt]
    if seen[key] then
      return nil, ("%d 行目と %d 行目が同じファイル名になります（%s）"):format(seen[key], i, name .. M.OUT2_EXT[r.fmt])
    end
    seen[key] = i
    r.folder, r.nfields = nil, nil
    r.name = name
  end
  return rows
end

-- 今までの設定（MASTER_BITS・SRATE・FORMAT2・DITHER_MODE・PAT_*）を一覧の形にしたもの。並びは書き出す順と同じ。
-- ディザーの行は「ディザーを掛ける設定のとき」に入る（トラックが実際にあるかはここでは見ない）。
function M.legacy_dither_of(cfg)
  local bits = M.wav_format_key(cfg.MASTER_BITS) or "pcm24"
  if not M.bits_is_fixed(bits) then return "none" end
  if cfg.DITHER_MODE == "reaper" then return "reaper" end
  if cfg.DITHER_MODE == "track" then return (M.dither_host_kind(bits) == "d16") and "track16" or "track24" end
  return "none"
end
function M.legacy_rows_2mix(tab, cfg)
  local bits = M.wav_format_key(cfg.MASTER_BITS) or "pcm24"
  local sr = math.floor(tonumber(cfg.SRATE) or 0)
  local d = M.legacy_dither_of(cfg)
  local f2 = (cfg.FORMAT2 == "aac" or cfg.FORMAT2 == "mp3") and cfg.FORMAT2 or nil
  local rows = {}
  if tab == "preview" then
    rows[#rows + 1] = { fmt = "wav", srate = sr, bits = bits, dither = d, name = "" }
    if f2 then rows[#rows + 1] = { fmt = f2, dither = "none", name = "" } end
  else
    rows[#rows + 1] = { fmt = "wav", srate = sr, bits = bits, dither = "none", name = tostring(cfg.PAT_NODITHER or "") }
    if f2 then rows[#rows + 1] = { fmt = f2, dither = "none", name = tostring(cfg.PAT_AAC or "") } end
    if d ~= "none" then
      rows[#rows + 1] = { fmt = "wav", srate = sr, bits = bits, dither = d, name = tostring(cfg.PAT_DITHERED or "") }
    end
  end
  return rows
end

-- 今までどおりの道を通るか。一覧が空（保存していない古い設定も同じ）か、今までの設定から作った一覧と同じ文字なら true。
function M.is_classic_2mix(cfg)
  if type(cfg) ~= "table" then return true end
  local s = cfg.OUTPUTS_2MIX
  if s == nil or (type(s) == "string" and not s:match("%S")) then return true end
  return s == M.serialize_outputs_2mix(M.legacy_rows_2mix(cfg.TAB, cfg))
end

-- REFERENCE に入れるファイルを選ぶ（v2.11.0）。outs … { { path, fmt, dither, version }, ... }（書き出した順）
--   Preview: 透かしなし（version="clean"）を書き出した回はその中から、無ければ透かしあり（"marked"）から。
--   その中で: ディザーなしの WAV → 最初の WAV → 最初のファイル。exists(path) が偽のファイルは使わない。
function M.pick_ref_output(outs, exists)
  local has_clean = false
  for _, o in ipairs(outs or {}) do if o.version == "clean" then has_clean = true end end
  local pool = {}
  for _, o in ipairs(outs or {}) do
    if (not has_clean or o.version == "clean") and (not exists or exists(o.path)) then pool[#pool + 1] = o end
  end
  for _, o in ipairs(pool) do if o.fmt == "wav" and (o.dither or "none") == "none" then return o end end
  for _, o in ipairs(pool) do if o.fmt == "wav" then return o end end
  return pool[1]
end

-- フォルダの深さ（I_FOLDERDEPTH の並び）から、各トラックの親の番号（0 = 一番上の段）を求める
function M.parents_from_depths(depths)
  local parents, stack = {}, {}
  for i, d in ipairs(depths) do
    parents[i] = stack[#stack] or 0
    if d >= 1 then stack[#stack + 1] = i
    elseif d < 0 then for _ = 1, -d do stack[#stack] = nil end end
  end
  return parents
end

-- REFERENCE（ref 番目）に新しいトラックを足すときの深さ（v2.11.0、v2.11.1 から子があれば最初の直接の子）。
--   L … REFERENCE の最後の子孫（子が無ければ REFERENCE 自身）、m … L の REFERENCE からの段数（自身なら 0）。
--   L の深さ → -(m-1)、新しいトラックの深さ → (L の元の深さ) + (m-1)。ほかのトラックの親は変わらない。
-- 戻り値: { after = L（この後ろに入れる）, new_depth = 新しいトラックの深さ, changes = { [番号] = 新しい深さ } }
function M.ref_place_plan(depths, ref)
  local L, m = ref, 0
  if (depths[ref] or 0) >= 1 then
    local level = 1
    for i = ref + 1, #depths do
      L, m = i, level
      level = level + depths[i]
      if level <= 0 then break end
    end
  end
  local dL = depths[L] or 0
  -- v2.11.1: つこさん「新しいのが左(上)に来てほしい」。子があるときは REFERENCE のすぐ下（最初の直接の子）に深さ 0 で入れる。
  -- 子が無いときは今までどおり（REFERENCE をフォルダにして、閉じを新しいトラックへ）。last は前の版を探す範囲の終わり。
  if L ~= ref then return { after = ref, new_depth = 0, changes = {}, last = L } end
  return { after = L, new_depth = dL + (m - 1), changes = { [L] = -(m - 1) }, last = L }
end

-- 上の計画を当てた深さの並び（試験用）。戻り値: 新しい並び, 新しいトラックの番号
function M.ref_apply_plan(depths, plan)
  local out = {}
  for i, d in ipairs(depths) do out[i] = (plan.changes[i] ~= nil) and plan.changes[i] or d end
  table.insert(out, plan.after + 1, plan.new_depth)
  return out, plan.after + 1
end

-- ===========================================================================
-- 既定値
-- ===========================================================================
-- 3タブに共通する項目
local COMMON = {
  -- 書き出し先の親フォルダ（REAPERのレンダー画面でいう「ディレクトリ」）。
  -- 空なら、いまプロジェクトに設定されている書き出し先をそのまま使う（Phase 1 と同じ動き）。
  OUTPUT_DIR          = "",
  BUS_NAME            = "2MIXBUS",   -- まとめ役の2mixトラック名
  MASTER_NAME         = "MASTER",    -- ReaInsert＋マスターチェーンを持つフォルダトラック名
  REAINSERT_MATCH     = "reainsert", -- FX名にこの文字列を含むものをReaInsertとみなす（小文字比較）
  DITHER_TRACK_NAME   = "Dither",    -- （旧方式）MASTER を包むディザー用フォルダトラック名（完全一致）
  -- v2.8.0: ディザーを載せた一番上の段の普通のトラック（大文字小文字・前後の空白は区別しない）。
  -- 2mix の 3 タブは 2mix のビット深度で選び（24 bit → 24bit、16 bit → 16bit）、Mastering は出力の行ごとに選ぶ。
  DITHER24_TRACK_NAME = "24bit Dither",
  DITHER16_TRACK_NAME = "16bit Dither",
  -- 書き出す範囲の決め方。"bus_items"=2MIXBUSのアイテムの端から端 / "timesel" / "project"
  RANGE_MODE          = "bus_items",
  -- 書き出しのサンプルレート。0 は「プロジェクトと同じ」（REAPERの RENDER_SRATE=0。
  -- 2026-09-21 に MacBook Pro で、44.1kHz のプロジェクトを 0 で書き出して
  -- 出来たWAVの頭が 44100 になることを確かめた）。
  SRATE               = 48000,
  -- FX処理のサンプルレート（v2.7.0）。0 = プロジェクトの動作レート（自動）。MASTER チェーンを通す中間
  -- （ハード通し・Pass M）と Hardware Print のプリントはこのレートで処理する。SRATE は出力のサンプルレート。
  FX_SRATE            = 0,
  -- サンプルレートを変える必要が出たときの変換のやり方（REAPERの「リサンプルモード」）。
  -- 番号は REAPER の一覧の並びそのもの。10 = r8brain free（最高品質、速い）。
  RESAMPLE_MODE       = 10,
  CHANNELS            = 2,
  MASTER_BITS         = 24,          -- 納品するマスターのビット深度
  STEM_BITS           = 64,          -- 中間素材・premaster・パラのビット深度
  FORMAT2             = "aac",       -- 2つ目の形式 "none" / "aac" / "mp3"
  -- ディザーのかけ方。"track"=Ditherトラックのプラグイン / "reaper"=REAPER本体 / "none"=かけない
  DITHER_MODE         = "track",
  REAPER_DITHER_BITS  = 3,
  TMP_PREFIX          = "_tmp_hwpass_$project", -- ハード通しの中間ファイル名。最後に消す
  HW_DROPOUT_CHECK    = true,        -- v2.12.0: ハード書き出し後に音飛びを自動検出し、異常があれば自動で回し直す
  HW_DROPOUT_RETRIES  = 2,           -- v2.12.0: 音飛び検出時の最大リトライ回数（0〜5）
  SHOW_DONE_POPUP     = true,
  DRY_RUN             = false,
  LOG_DIR             = "",          -- 空ならREAPERのリソースフォルダ
  LOG_KEEP            = 20,        -- 実行記録を何本残すか（窓では触らせない）
}

local PER_TAB = {
  -- v2.10.0: 2mix Render / 2mix Preview の名前に $renderno（書き出し番号。この曲で書き出しに成功した回数＋1。
  -- 01, 02, … 99, 100）を入れた。$renderno はこのスクリプトが REAPER に渡す前に置き換える（REAPER の
  -- ワイルドカードではない）。
  mix2 = {
    SNAPSHOT_ON     = true,   -- v2.10.0: 書き出しのあと SWS スナップショットを残す（タブごとの設定）
    PAT_NODITHER    = "bounce/$project_$renderno_$date_youtube_no_dither",   -- Pass U のWAV（納品物）
    PAT_AAC         = "bounce/$project_$renderno_$date_sample",              -- Pass U の副形式の最終的な名前
    PAT_DITHERED    = "bounce/$project_$renderno_$date_distribute_dithered", -- Pass D のWAV
    DEFAULT_PATTERN = "bounce/$project_$renderno_$date",                     -- ディザー無しのときの名前
    -- v2.11.0: 出力の一覧（空 ＝ 今までどおり。M.is_classic_2mix）と「REFERENCE に入れる」
    OUTPUTS_2MIX    = "",
    REF_ON          = false,
    REF_TRACK_NAME  = "REFERENCE",
  },
  preview = {
    SNAPSHOT_ON        = true,   -- v2.10.0: 書き出しのあと SWS スナップショットを残す（タブごとの設定）
    PREVIEW_TRACK_NAME = "PREVIEWONLY",
    PREVIEW_PATTERN    = "bounce/$project_$renderno_$date_sample",      -- 透かし版（Pass D）の名前
    PREVIEW_TMP_U      = "bounce/_tmp_undith_$project_$date_sample",    -- Pass U（副形式を取るためだけ）
    DEFAULT_PATTERN    = "bounce/$project_$renderno_$date",             -- クリーン版の名前
    CLEAN_TMP_U        = "bounce/_tmp_undith_$project_$date",           -- クリーン版の Pass U
    -- v2.10.0: 窓の「透かしあり」「透かしなし」の2つのチェック。どちらか1つ以上が要る。
    -- RENDER_CLEAN_TOO は「透かしなし」（キーの名前は昔のまま。昔の true は、あり・なしの両方になる）。
    RENDER_MARKED      = true,   -- 「透かしあり」の版を書き出す
    RENDER_CLEAN_TOO   = false,  -- 「透かしなし」の版を書き出す
    DUCK_DB            = -12.0,  -- 本編を下げる量
    DUCK_PRE           = 0.100,  -- 声の何秒手前で下げ切るか
    DUCK_FADE_IN       = 0.150,  -- 下げるフェード時間
    DUCK_RELEASE       = 0.300,  -- 声の後、復帰にかける時間
    -- v2.11.0: 出力の一覧（空 ＝ 今までどおり。名前の欄は版の名前の後ろに付ける文字）と「REFERENCE に入れる」
    OUTPUTS_2MIX       = "",
    REF_ON             = false,
    REF_TRACK_NAME     = "REFERENCE",
  },
  para = {
    -- 書き出し先の土台（$song ＝このスクリプトが決める曲名。他はREAPERのワイルドカード）。
    -- つこさんが旧スクリプトで使っていた形をそのまま初期値にしてある。
    DELIVERY_BASE       = "bounce/$song_processed data_BPM$tempo",
    PARA_RANGE          = "project",         -- "project" / "timesel"
    EXPORT_MASTER_CHAIN = true,
    PARA_KEEP_FOLDERS   = true,
    PARA_VIA_PARENT     = true,
    PARA_SOLO_EACH      = true,
    PARA_SOLO_MASTERMIX = true,
    SUFFIX_DITHERED     = "_distribute_dithered",
    SUFFIX_NODITHER     = "_youtube_no_dither",
    SUFFIX_AAC          = "_sample",
    SONG_NAME_RULE      = "strip_mix",       -- "strip_mix" / "project" / "title" / "custom"
    SONG_NAME_CUSTOM    = "",                -- SONG_NAME_RULE="custom" のときに使う曲名
    SONG_STRIP_WORDS    = { "mix", "mst", "master", "mastering", "ma", "pre", "premaster",
                            "rough", "demo", "ver", "v", "rev", "take", "fix", "final", "tmp" },
    MASTER_SUBFOLDER    = "Master",
    MIX_SUBFOLDER       = "Mix",
    CHAIN_SUBFOLDER     = "MasterChain",
    PRE_HW_DIR          = "1_before-hardware",
    POST_HW_DIR         = "2_after-hardware",
    NAME_PREMASTER      = "2MIXBUS(premaster)",
    NAME_HWINSERT       = "HardwareInsert",
    NAME_FALLBACK       = "SAMPLEMASTER",    -- Ditherトラックが無いときの1本の名前
    FORMAT2             = "aac",             -- 2つ目の形式（macは.m4a）
  },
  -- Hardware Print（旧 TUKO_VoComp_Render）。選んだアイテムをハードのコンプへ通して
  -- 書き出し、compressed フォルダの中に raw と同じ形のフォルダを作って並べ直す。
  -- 既定値は旧スクリプトの定数をそのまま写したもの（音とファイル名が変わらないように）。
  hwprint = {
    HW_PATTERN          = "vocomp/$track_pcd", -- 書き出し先（レンダー設定の根フォルダからの相対）
    RAW_TRACK_NAME      = "raw",               -- 元のアイテムが入っているフォルダトラック名
    DEST_TRACK_NAME     = "compressed",        -- 書き出した音を並べるフォルダトラック名
    BYPASS_MASTER_TRACK = true,                -- REAPERのマスタートラックのFXも一時的に切るか
    RESET_VOL_PAN       = true,                -- 書き出しのあいだ0dB・センターにするか（終わったら戻す）
    CHANNELS            = 1,                   -- モノ（旧スクリプトの FMT と同じ）
    MASTER_BITS         = 64,                  -- 64 bit FP（旧スクリプトの FMT と同じ）
    FORMAT2             = "none",              -- 副形式は作らない（ファイルは1本だけ）
  },
  -- Mastering（計画書/計画書_mastering.md、判断1〜8）。2MIXBUS 直下の曲ごとに
  -- 64bit float の中間を1回だけ作り（MASTER を通るのはここだけ）、そこから 48/24 WAV と DDP を作る。
  -- 曲目情報（CD-TEXT）とシートのURLはこの表ではなく、プロジェクトの記憶
  -- （ProjExtState "TUKONYA_RENDER_MASTERING"）に置く（.RPP と一緒に保存される）。
  mastering = {
    -- DITHER24_TRACK_NAME（48/24 WAV 用）/ DITHER16_TRACK_NAME（DDP 用）は v2.8.0 から COMMON（値は同じ）
    -- 出力の一覧（v2.5.0）。1行 = 「形式|サンプルレート|ビット深度|ディザー|フォルダ名」、行は「;」で区切る。
    --   形式 … wav / ddp / aac / mp3（DDP は1行まで）
    --   ディザー … track24（24bit Dither トラック）/ track16（16bit Dither トラック）/ reaper / none
    -- 既定は v2.4.0 と同じ2つ（48/24 WAV を 24bit Dither トラックで、DDP を 16bit Dither トラックで）。
    OUTPUTS             = "wav|48000|pcm24|track24|48-24;ddp|||track16|DDP",
    EXPORT_VERSIONS     = true,             -- 別版（曲フォルダの中のミュートした子。inst など）も書き出す（v2.6.1）
    -- 64bit の中間ファイルと MASTER の処理のサンプルレート（v2.6.3）。0 = プロジェクトの動作レート（自動）:
    -- プロジェクト設定でサンプルレートを固定していればその値、固定していなければオーディオ機器のレート。
    SRATE               = 0,
    GAP_FIRST           = 2.0,              -- 1曲目の頭までの無音（秒。REAPERの決まりで2秒以上）
    GAP_TRACKS          = 2.0,              -- 曲間（秒）
    STRIP_NUMBER        = true,             -- ファイル名と曲名から先頭の番号（「01 」など）を外す（判断5）
  },
}

local function deepcopy(v)
  if type(v) ~= "table" then return v end
  local t = {}
  for k, x in pairs(v) do t[k] = deepcopy(x) end
  return t
end
M.deepcopy = deepcopy

-- tab の既定値（共通＋タブ固有）を新しい表として返す
function M.defaults(tab)
  local per = PER_TAB[tab]
  if not per then return nil, ("知らないタブです: %s"):format(tostring(tab)) end
  local t = { TAB = tab }
  for k, v in pairs(COMMON) do t[k] = deepcopy(v) end
  for k, v in pairs(per)    do t[k] = deepcopy(v) end
  return t
end

-- ===========================================================================
-- 書き出し番号（v2.10.0）。$renderno を REAPER に渡す前に置き換える
-- ===========================================================================
M.RUN_TOKEN = "$renderno"

-- 番号の文字。2桁（01..99）、100 からは桁なりに。
function M.run_label(n)
  n = math.floor(tonumber(n) or 0)
  if n < 0 then n = 0 end
  return (n < 100) and string.format("%02d", n) or tostring(n)
end

-- パターンの $renderno を label に置き換える（直後が英字でないときだけ。$song と同じ決まり）
function M.fill_run_token(pattern, label)
  if type(pattern) ~= "string" then return pattern end
  return (pattern:gsub("%$renderno%f[%A]", function() return tostring(label) end))
end

-- 古い既定の名前（v2.9.1 まで）→ 新しい既定。保存してあった値がこの文字と完全に同じときだけ新しい既定へ移す。
-- 変えてある名前には触らない（その名前には番号が付かないだけ）。
M.OLD_RUN_PATTERNS = {
  mix2 = {
    PAT_NODITHER    = { "bounce/$project_$date_youtube_no_dither",   "bounce/$project_$renderno_$date_youtube_no_dither" },
    PAT_AAC         = { "bounce/$project_$date_sample",              "bounce/$project_$renderno_$date_sample" },
    PAT_DITHERED    = { "bounce/$project_$date_distribute_dithered", "bounce/$project_$renderno_$date_distribute_dithered" },
    DEFAULT_PATTERN = { "bounce/$project_$date",                     "bounce/$project_$renderno_$date" },
  },
  preview = {
    PREVIEW_PATTERN = { "bounce/$project_$date_sample", "bounce/$project_$renderno_$date_sample" },
    DEFAULT_PATTERN = { "bounce/$project_$date",        "bounce/$project_$renderno_$date" },
  },
}
-- t（保存してあった値の表。nil 可）の写しを返す。t は書き換えない。
function M.migrate_run_patterns(tab, t)
  local map = M.OLD_RUN_PATTERNS[tab]
  if not map or type(t) ~= "table" then return t end
  local out
  for k, pair in pairs(map) do
    if t[k] == pair[1] then
      out = out or deepcopy(t)
      out[k] = pair[2]
    end
  end
  return out or t
end

-- SWS スナップショットの名前: プロジェクト名（.RPP を除く）の最後の「_」より後ろ ＋「_」＋ 番号。
-- 「_」が無ければ名前ぜんぶ。名前が空（未保存）なら untitled。" と制御文字は SWS の保存形式を壊すので _ にする。
function M.snapshot_name(projname, n)
  local name = tostring(projname or ""):gsub("\\", "/"):match("([^/]*)$") or ""
  name = name:gsub("%.[Rr][Pp][Pp]$", "")
  if name == "" then name = "untitled" end
  local tail = name:match("^.*_([^_]*)$")
  local base = (tail and tail ~= "") and tail or name
  base = base:gsub('["%c]', "_")
  return base .. "_" .. M.run_label(n)
end

-- ===========================================================================
-- 検証（範囲チェック）
-- ===========================================================================
local ALLOWED_BITS = { [16] = true, [24] = true, [32] = true, [64] = true }
local ENUMS = {
  RANGE_MODE     = { bus_items = true, timesel = true, project = true },
  FORMAT2        = { none = true, aac = true, mp3 = true },
  DITHER_MODE    = { track = true, reaper = true, none = true },
  PARA_RANGE     = { project = true, timesel = true, bus_items = true },
  SONG_NAME_RULE = { strip_mix = true, project = true, title = true, custom = true },
}
-- 空文字を許さない文字列のキー
local NONEMPTY = {
  BUS_NAME = true, MASTER_NAME = true, DITHER_TRACK_NAME = true, REAINSERT_MATCH = true,
  TMP_PREFIX = true, PAT_NODITHER = true, PAT_AAC = true, PAT_DITHERED = true,
  DEFAULT_PATTERN = true, PREVIEW_TRACK_NAME = true, PREVIEW_PATTERN = true,
  PREVIEW_TMP_U = true, CLEAN_TMP_U = true, MASTER_SUBFOLDER = true, MIX_SUBFOLDER = true,
  CHAIN_SUBFOLDER = true, NAME_PREMASTER = true, NAME_HWINSERT = true, NAME_FALLBACK = true,
  HW_PATTERN = true, RAW_TRACK_NAME = true, DEST_TRACK_NAME = true,
  DITHER24_TRACK_NAME = true, DITHER16_TRACK_NAME = true, REF_TRACK_NAME = true,
}

-- 1つのキーの値を見る。戻り値: ok, 理由
local function check_key(tab, k, v)
  local def = M.defaults(tab)[k]
  if def == nil then return true end           -- 知らないキーは素通し（窓の追加項目など）
  if ENUMS[k] then
    if type(v) ~= "string" or not ENUMS[k][v] then
      return false, ("%s の値が不正です（%s）"):format(k, tostring(v))
    end
    return true
  end
  if k == "OUTPUTS_2MIX" then   -- v2.11.0: 空は「今までどおり」
    if type(v) ~= "string" then return false, "出力の一覧は文字にしてください" end
    if not v:match("%S") then return true end
    local _, why = M.parse_outputs_2mix(v, tab)
    if why then return false, "出力の一覧が正しくありません: " .. why end
    return true
  end
  if k == "OUTPUTS" then
    local _, why = M.parse_outputs(v)
    if why then return false, "出力の一覧が正しくありません: " .. why end
    return true
  end
  if k == "PARA_BITS" or k == "MASTER_BITS" or k == "STEM_BITS" then
    -- 数字（8/16/24/32/64。昔の書き方）でも、名前（"pcm24" など）でも受ける
    if not M.wav_format_key(v) then
      return false, ("%s の形式が分かりません（%s）"):format(k, tostring(v))
    end
    return true
  end
  if k == "SRATE" or k == "FX_SRATE" then
    -- 0 は「プロジェクトと同じ」。それ以外は正の数。
    if type(v) ~= "number" or v < 0 then return false, ("%s は 0（プロジェクトと同じ）か正の数にしてください"):format(k) end
    return true
  end
  if k == "GAP_FIRST" then
    -- REAPERの決まり: 1曲目の INDEX1 は 2 秒以降（[ddp_help]）
    if type(v) ~= "number" or v < 2 or v > 60 then return false, "1曲目の前の無音は 2〜60 秒にしてください" end
    return true
  end
  if k == "GAP_TRACKS" then
    if type(v) ~= "number" or v < 0 or v > 60 then return false, "曲間は 0〜60 秒にしてください" end
    return true
  end
  if k == "RESAMPLE_MODE" then
    if type(v) ~= "number" or v < 0 or v > 63 or v ~= math.floor(v) then
      return false, "RESAMPLE_MODE は 0〜63 の整数にしてください"
    end
    return true
  end
  if k == "CHANNELS" then
    if type(v) ~= "number" or v < 1 or v > 64 then return false, "CHANNELS は 1〜64 にしてください" end
    return true
  end
  if k == "REAPER_DITHER_BITS" then
    if type(v) ~= "number" or v < 0 or v > 31 then return false, "REAPER_DITHER_BITS は 0〜31 にしてください" end
    return true
  end
  if k == "HW_DROPOUT_RETRIES" then
    if type(v) ~= "number" or v < 0 or v > 5 or v ~= math.floor(v) then
      return false, "HW_DROPOUT_RETRIES は 0〜5 の整数にしてください"
    end
    return true
  end
  if k == "LOG_KEEP" then
    if type(v) ~= "number" or v < 1 then return false, "LOG_KEEP は 1 以上にしてください" end
    return true
  end
  if k == "DUCK_DB" then
    if type(v) ~= "number" or v > 0 or v < -96 then return false, "DUCK_DB は -96〜0 dB にしてください" end
    return true
  end
  if k == "DUCK_PRE" or k == "DUCK_FADE_IN" or k == "DUCK_RELEASE" then
    if type(v) ~= "number" or v < 0 or v > 10 then return false, ("%s は 0〜10 秒にしてください"):format(k) end
    return true
  end
  if k == "SONG_STRIP_WORDS" then
    if type(v) ~= "table" or #v == 0 then return false, "SONG_STRIP_WORDS は空でない一覧にしてください" end
    for _, x in ipairs(v) do
      if type(x) ~= "string" or x == "" then return false, "SONG_STRIP_WORDS は空でない文字列の一覧にしてください" end
    end
    return true
  end
  if type(def) == "boolean" then
    if type(v) ~= "boolean" then return false, ("%s は true/false にしてください（%s）"):format(k, tostring(v)) end
    return true
  end
  if type(def) == "number" then
    if type(v) ~= "number" then return false, ("%s は数にしてください（%s）"):format(k, tostring(v)) end
    return true
  end
  if type(def) == "string" then
    if type(v) ~= "string" then return false, ("%s は文字にしてください（%s）"):format(k, tostring(v)) end
    if NONEMPTY[k] and v == "" then return false, ("%s を空にはできません"):format(k) end
    return true
  end
  return true
end

-- v2.8.0: 全タブ共通になった『24bit Dither』／『16bit Dither』の名前。v2.7.x までは Mastering の
-- 設定だけが持っていたので、あるタブの記憶に無ければ、Mastering の記憶に残っている値を引き継ぐ。
M.SHARED_DITHER_KEYS = { "DITHER24_TRACK_NAME", "DITHER16_TRACK_NAME" }
-- own … そのタブの記憶（1 段ぶん。nil 可）、mst … Mastering の同じ段の記憶（nil 可）。
-- 戻り値: 引き継いだ値だけの表（own に値があるキーは入れない。own も mst も書き換えない）
function M.inherit_shared_dither(own, mst)
  local out = {}
  if type(mst) ~= "table" then return out end
  for _, k in ipairs(M.SHARED_DITHER_KEYS) do
    local mine = (type(own) == "table") and own[k] or nil
    local v = mst[k]
    if mine == nil and type(v) == "string" and v ~= "" then out[k] = v end
  end
  return out
end

-- 既定値に loaded を重ねる。不正な値は既定値に戻し、警告を積む。
-- 戻り値: 設定の表, 警告の一覧
function M.merge(tab, loaded)
  local s = M.defaults(tab)
  if not s then return nil, { ("知らないタブです: %s"):format(tostring(tab)) } end
  local w = {}
  if type(loaded) ~= "table" then return s, w end
  if tab == "mastering" then loaded = M.migrate_mastering(deepcopy(loaded)) end
  for k, v in pairs(loaded) do
    if k ~= "TAB" then
      local ok, why = check_key(tab, k, v)
      if ok then
        s[k] = deepcopy(v)
      else
        w[#w + 1] = ("%s。既定値 %s を使います。"):format(why, tostring(s[k]))
      end
    end
  end
  return s, w
end

-- 表全体を見る。戻り値: ok, 最初に見つかった理由
function M.validate(t)
  if type(t) ~= "table" then return false, "設定が表ではありません" end
  local tab = t.TAB
  if not PER_TAB[tab] then return false, ("タブ（TAB）が不正です: %s"):format(tostring(tab)) end
  local def = M.defaults(tab)
  for k in pairs(def) do
    if t[k] == nil then return false, ("設定 %s がありません"):format(k) end
  end
  local keys = {}
  for k in pairs(t) do keys[#keys + 1] = k end
  table.sort(keys)
  for _, k in ipairs(keys) do
    if k ~= "TAB" then
      local ok, why = check_key(tab, k, t[k])
      if not ok then return false, why end
    end
  end
  -- 曲名を「入力...」にしたのに、何も書いていない
  if t.SONG_NAME_RULE == "custom" and (type(t.SONG_NAME_CUSTOM) ~= "string" or t.SONG_NAME_CUSTOM == "") then
    return false, "曲名に「入力...」を選んだときは、曲名を書いてください"
  end
  return true
end

-- ===========================================================================
-- 文字列にする／戻す（JSONは使えないので、Luaの表そのままの書き方）
-- ===========================================================================
local function quote(s)
  return ("%q"):format(s):gsub("\\\n", "\\n")
end

local function ser(v, indent)
  local t = type(v)
  if t == "string" then return (quote(v)) end
  if t == "boolean" then return tostring(v) end
  if t == "number" then
    if v == math.floor(v) and math.abs(v) < 2 ^ 53 then return ("%d"):format(v) end
    return ("%.17g"):format(v)
  end
  if t ~= "table" then error("設定に入れられない値です: " .. t) end
  -- v2.6.4: 1 行で書く（改行を入れない）。REAPER は ExtState の値を reaper-extstate.ini に 1 行で残すので、
  -- 改行があると再起動のあとに最初の行（「return {」）しか戻らなかった（2026-09-25 つこさんの Studio で確認）。
  local pad, pad2 = "", " "
  local out = { "{" }
  local n = #v
  if n > 0 then
    for i = 1, n do out[#out + 1] = pad2 .. ser(v[i], indent + 2) .. "," end
  end
  local keys = {}
  for k in pairs(v) do
    if not (type(k) == "number" and k >= 1 and k <= n and k == math.floor(k)) then
      if type(k) ~= "string" then error("設定のキーは文字だけにしてください") end
      keys[#keys + 1] = k
    end
  end
  table.sort(keys)
  for _, k in ipairs(keys) do
    out[#out + 1] = ("%s[%s] = %s,"):format(pad2, quote(k), ser(v[k], indent + 2))
  end
  out[#out + 1] = pad .. " }"
  return table.concat(out, "")
end

-- 1 行（改行を含まない）。文字の中の改行は \n と書く（%q の「\ と改行」を直す）。deserialize がその逆。
function M.serialize(t)
  return "return " .. ser(t, 0)
end

-- 文字列を表に戻す。安全のため、何も呼べない空の環境で読む。
function M.deserialize(text)
  if type(text) ~= "string" or text == "" then return nil, "設定の文字列が空です" end
  local chunk, err = load(text, "settings", "t", {})
  if not chunk then return nil, "設定を読めません: " .. tostring(err) end
  local ok, v = pcall(chunk)
  if not ok then return nil, "設定を読めません: " .. tostring(v) end
  if type(v) ~= "table" then return nil, "設定が表ではありません" end
  return v
end

-- ===========================================================================
-- 曲名の決め方（旧 TUKONYA_MasterParaRender の M.song_name をそのまま）
-- ===========================================================================
function M.song_name(projfile, rule, words, custom)
  if rule == "custom" then return tostring(custom or "") end
  local name = tostring(projfile or "")
  name = name:gsub("\\", "/"):match("([^/]*)$") or ""
  name = name:gsub("%.[Rr][Pp][Pp]$", "")
  if rule == "title" then return "$title" end
  if rule == "project" then return name end
  words = words or PER_TAB.para.SONG_STRIP_WORDS
  local lname = name:lower()
  local best
  for _, word in ipairs(words) do
    local w = tostring(word or ""):lower()
    if w ~= "" then
      local from = 1
      while true do
        local st, en = lname:find("_" .. w, from, true)
        if not st then break end
        local q = en + 1
        local b = lname:byte(q)
        while b and b >= 48 and b <= 57 do q = q + 1; b = lname:byte(q) end
        local nxt = lname:sub(q, q)
        if nxt == "" or nxt == "_" or nxt == "-" or nxt == " " then
          if not best or st < best then best = st end
          break
        end
        from = st + 1
      end
    end
  end
  if best then
    local cut = name:sub(1, best - 1)
    if cut ~= "" then return cut end
  end
  return name
end

-- 時刻の表示（0:03.500 の形）
function M.fmt_time(t)
  t = tonumber(t) or 0
  if t < 0 then t = 0 end
  local m = math.floor(t / 60)
  return ("%d:%06.3f"):format(m, t - m * 60)
end

-- DELIVERY_BASE の中の "$song" だけを曲名に差し替える（他のワイルドカードはREAPERに渡す）
function M.resolve_delivery_base(base, song)
  if type(base) ~= "string" then return base end
  if type(song) ~= "string" then song = tostring(song or "") end
  return (base:gsub("%$song%f[%A]", function() return song end))
end

-- v2.10.1（Para + 2mix）: 納品フォルダ（DELIVERY_BASE の最後の部品）に番号を付ける。
-- 「パターンの最後の部品」の末尾に "_001" を足す。n が 0 または nil なら何も足さない。
-- 末尾の "/" は落とす。空のとき・番号が範囲外のときは nil。
function M.numbered_base(base, n)
  if type(base) ~= "string" then return nil end
  local b = base:gsub("[/\\]+$", "")
  if b == "" then return nil end
  if n == nil or n == 0 then return b end
  if type(n) ~= "number" or n < 1 or n > 999 then return nil end
  return b .. ("_%03d"):format(n)
end

-- REAPER が返した書き出し先（絶対パス）から、納品フォルダの絶対パスを求める。
-- target は「<納品フォルダ>/<master_sub>/<probe_name>」の形でなければならない（違えば nil）。
function M.para_top_from_target(target, master_sub, probe_name)
  if type(target) ~= "string" or target == "" then return nil end
  local t = target:gsub("\\", "/")
  local tail = "/" .. tostring(master_sub):gsub("\\", "/") .. "/" .. tostring(probe_name)
  if #t <= #tail or t:sub(-#tail) ~= tail then return nil end
  local top = t:sub(1, #t - #tail)
  if top == "" or not top:find("/", 2, true) then return nil end   -- ルート直下や相対パスは納品フォルダとみなさない
  return top
end

-- p が top の中（top 自身は含まない）にあるか
function M.path_inside(top, p)
  if type(top) ~= "string" or type(p) ~= "string" or top == "" then return false end
  local a, b = top:gsub("\\", "/"), p:gsub("\\", "/")
  a = a:gsub("/+$", "")
  return #b > #a + 1 and b:sub(1, #a + 1) == a .. "/"
end

-- ===========================================================================
-- 実行記録のファイル名と世代管理
-- ===========================================================================
M.LOG_PREFIX  = "TUKONYA_Render_"
M.LOG_PATTERN = "^TUKONYA_Render_%d%d%d%d%d%d%d%d_%d%d%d%d%d%d%.log$"

function M.log_filename(stamp) return M.LOG_PREFIX .. stamp .. ".log" end

local function path_sep(dir) return dir:find("\\") and "\\" or "/" end
M.path_sep = path_sep

function M.rotate_logs(dir, keep, listfiles, removefile)
  local removed, failed = {}, {}
  if type(dir) ~= "string" or dir == "" then return removed, failed end
  if type(keep) ~= "number" or keep < 1 then return removed, failed end
  pcall(listfiles, dir, -1)
  local names = {}
  local i = 0
  while i < 100000 do
    local ok, n = pcall(listfiles, dir, i)
    if not ok or type(n) ~= "string" then break end
    if n:match(M.LOG_PATTERN) then names[#names + 1] = n end
    i = i + 1
  end
  table.sort(names)
  local sep = path_sep(dir)
  for k = 1, #names - keep do
    local ok, err = removefile(dir .. sep .. names[k])
    if ok then removed[#removed + 1] = names[k]
    else failed[#failed + 1] = ("%s（%s）"):format(names[k], tostring(err)) end
  end
  return removed, failed
end

return M
