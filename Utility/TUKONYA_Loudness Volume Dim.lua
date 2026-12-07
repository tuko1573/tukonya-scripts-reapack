--[[
  TUKONYA_Loudness Volume Dim.lua
  モニターFX の「TUKONYA Loudness Volume」の Active を入れ替える（dim の入り切り）。
  ショートカット・ツールバー・Stream Deck に割り当てて使う。
  Toggles "Active" of TUKONYA Loudness Volume in the monitoring FX chain (a dim switch).
  - 無ければモニターFX の最後に入れ、Volume -10 dB・Depth 100 % で dim を入れる。
  - FX のバイパスではなく Active を切り替える（バイパスの入り切りはプチッと鳴る。2026-12-07 測定）。
  - 他のモニターFX には触らない。
--]]
local r = reaper
local MON = 0x1000000            -- モニターFX の番号の下駄
local P_VOL, P_DEPTH, P_ACTIVE = 0, 1, 2
-- ReaPack の置き場所を先に指す（入れた直後は REAPER が名前をまだ覚えていない。同じ名前の古い写しが他にあっても配布版を選ぶ）
local ADD_NAMES = { "Tukonya Scripts/Utility/TUKONYA_LoudnessVolume.jsfx", "JS: TUKONYA Loudness Volume",
                    "TUKONYA_LoudnessVolume.jsfx" }
local A_MON_BYPASS = 41884       -- モニタリングFX: バイパスを切替（チェーン全体）

local function is_ours(master, idx)
  local ok, ident = r.TrackFX_GetNamedConfigParm(master, idx, "fx_ident")
  if ok and type(ident) == "string" and ident:lower():find("tukonya_loudnessvolume", 1, true) then return true end
  local _, name = r.TrackFX_GetFXName(master, idx, "")
  return type(name) == "string" and name:lower():find("tukonya loudness volume", 1, true) ~= nil
end

local function find_all(master)
  local found = {}
  for i = 0, (r.TrackFX_GetRecCount(master) or 0) - 1 do
    if is_ours(master, MON + i) then found[#found + 1] = MON + i end
  end
  return found
end

local function add_last(master)
  for _, name in ipairs(ADD_NAMES) do
    local fx = r.TrackFX_AddByName(master, name, true, -1)   -- -1 = モニターFX の最後に新しく入れる
    if fx and fx >= 0 then
      if fx < MON then fx = MON + fx end
      r.TrackFX_SetParam(master, fx, P_VOL, -10)
      r.TrackFX_SetParam(master, fx, P_DEPTH, 100)
      r.TrackFX_SetParam(master, fx, P_ACTIVE, 0)
      return fx
    end
  end
  return nil
end

local master = r.GetMasterTrack(0)
local found = find_all(master)
local fx
if #found == 0 then
  fx = add_last(master)
  if not fx then
    r.MB("TUKONYA Loudness Volume が見つかりません。ReaPack の Browse packages で「TUKONYA Loudness Volume」が入っているか確かめてください。", "TUKONYA Loudness Volume Dim", 0)
    return
  end
elseif #found > 1 then
  r.MB("モニターFX に TUKONYA Loudness Volume が " .. #found .. " 個あります。1つにしてから押してください。", "TUKONYA Loudness Volume Dim", 0)
  return
else
  fx = found[1]
end

-- バイパスされていたら有効に戻す（入り切りは Active で行う）
if not r.TrackFX_GetEnabled(master, fx) then r.TrackFX_SetEnabled(master, fx, true) end

-- 今 dim が効いているか（Active オンで音量が 0 dB より下）で決める。入れるとき 0 dB なら -10 dB にする
local vol = r.TrackFX_GetParam(master, fx, P_VOL)
local on = not (r.TrackFX_GetParam(master, fx, P_ACTIVE) >= 0.5 and vol < -0.05)
if on and vol >= -0.05 then r.TrackFX_SetParam(master, fx, P_VOL, -10) end
r.TrackFX_SetParam(master, fx, P_ACTIVE, on and 1 or 0)

-- 自分のトグル状態（ツールバー・Stream Deck の点灯）を合わせる
local _, _, sec, cmd = r.get_action_context()
r.SetToggleCommandState(sec, cmd, on and 1 or 0)
r.RefreshToolbar2(sec, cmd)

-- モニターFX 全体がバイパスされていると音は変わらない。dim を入れたときだけ知らせる
if on and r.GetToggleCommandState(A_MON_BYPASS) == 1 then
  r.MB("モニターFX 全体がバイパスになっているので、音量は変わりません。モニターFX のバイパスを外すと dim が効きます。", "TUKONYA Loudness Volume Dim", 0)
end

-- 取り消し履歴に「ReaScript: Run」を積まない
r.defer(function() end)
