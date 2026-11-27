-- MinimalLyrics v2 -- sinkronisasi lirik YouTube (WebNowPlaying + LRCLIB + fallback)
-- Afzal, 2026

local mStatus, mTitle, mArtist, mDuration, mPosition, mState, mApi
local offset = 0
local fillEnabled = true
local fillColor, activeColor, sideColor
local meterCfg = {}

local ANIM_DUR = 0.22
local lastGeom = {}

local function parseColor(value)
  local s = tostring(value or '')
  local r, g, b, a = s:match('(%d+)%s*,%s*(%d+)%s*,%s*(%d+)%s*,?%s*(%d*)')
  local function clamp(v, fallback)
    v = tonumber(v)
    if not v then return fallback end
    return math.max(0, math.min(255, math.floor(v + 0.5)))
  end
  return {
    r = clamp(r, 255),
    g = clamp(g, 255),
    b = clamp(b, 255),
    a = clamp(a, 255),
  }
end

function Initialize()
  mStatus   = SKIN:GetMeasure('mStatus')
  mTitle    = SKIN:GetMeasure('mTitle')
  mArtist   = SKIN:GetMeasure('mArtist')
  mDuration = SKIN:GetMeasure('mDuration')
  mPosition = SKIN:GetMeasure('mPosition')
  mState    = SKIN:GetMeasure('mState')
  mApi      = SKIN:GetMeasure('mApi')
  offset = tonumber(SKIN:GetVariable('LyricOffset', '0')) or 0

  -- Dua varian: Fill = karaoke gradient, Normal = teks aktif polos.
  local variant = tostring(SKIN:GetVariable('LyricVariant', 'Fill')):lower()
  fillEnabled = (variant ~= 'normal' and variant ~= 'none'
    and variant ~= 'off' and variant ~= '0')
  local accent, idle = '90,170,255,255', '45,45,52,255'
  SKIN:Bang('!SetOption', 'MeterVariantNormal', 'SolidColor',
    fillEnabled and idle or accent)
  SKIN:Bang('!SetOption', 'MeterVariantFill', 'SolidColor',
    fillEnabled and accent or idle)

  fillColor   = parseColor(SKIN:GetVariable('FillColor', '255,196,92,255'))
  activeColor = parseColor(SKIN:GetVariable('ActiveColor', '255,255,255,250'))
  sideColor   = parseColor(SKIN:GetVariable('SideColor', '255,255,255,100'))

  local pad = tonumber(SKIN:GetVariable('SkinPad', '6')) or 6
  local fsSide = tonumber(SKIN:GetVariable('FontSizeSide', '13')) or 13
  local fsActive = tonumber(SKIN:GetVariable('FontSizeActive', '21')) or 21
  local wrap = math.floor(tonumber(SKIN:GetVariable('LyricWrapLines', '2')) or 2)
  if wrap < 1 then wrap = 1 end
  if wrap > 4 then wrap = 4 end

  -- Tinggi meter disiapkan untuk beberapa baris agar ClipString tidak
  -- memotong lirik panjang menjadi "...". Rumus ini harus sinkron dengan .ini.
  local sideH = fsSide * wrap + 12
  local activeH = fsActive * wrap + 16
  local yPrev = pad
  local yActive = yPrev + sideH + 6
  local yNext = yActive + activeH + 10

  meterCfg = {
    MeterPrev   = { y = yPrev,   off = 10, a0 = 30,  a1 = sideColor.a,   color = sideColor },
    MeterActive = { y = yActive, off = 14, a0 = 140, a1 = activeColor.a, color = activeColor },
    MeterNext   = { y = yNext,   off = 18, a0 = 25,  a1 = sideColor.a,   color = sideColor },
  }
  lastGeom = {}
end

local currentKey = ''
local rawTitle, rawArtist = '', ''
local queryTitle, queryArtist = '', ''
local duration = 0
local lines = {}
local unsynced = false
local missing = false
local cache = {}

local queue = {}
local queueIdx = 0
local pendingKey = ''
local bestPlain = nil

local lastIdx = -1
local animStart = 0

-- Posisi dari plugin biasanya update ~1 detik sekali. Di antara dua update,
-- posisi di-interpolasi supaya lirik plain tidak melompat.
local lastRawPos, lastPosClock = 0, 0

local NOISE = {
  'official music video', 'official lyric video', 'official audio',
  'official video', 'music video', 'lyric video', 'video lyrics',
  'full video', 'audio only', 'visualizer', 'visualiser',
  'subtitled', 'english sub', 'karaoke version',
  'official', 'lyrics', 'lyric', 'audio', 'video', 'mv', 'vevo',
  'hd', 'hq', '4k', '1080p', '720p', 'cc', 'teaser',
}

-- Kata pendek seperti "lyrics" atau "video" hanya dibuang di awal/akhir judul.
-- Di tengah judul bisa jadi bagian nama (mis. "No Lyrics Anywhere"), jadi aman.
local EDGE_NOISE = {
  official = true, lyrics = true, lyric = true, audio = true, video = true,
  mv = true, vevo = true, hd = true, hq = true, ['4k'] = true,
  ['1080p'] = true, ['720p'] = true, cc = true, teaser = true,
}

local function stripNoise(s, w)
  if EDGE_NOISE[w] then
    s = s:gsub('^%s*' .. w .. '%s+', '')
    s = s:gsub('%s+' .. w .. '%s*$', '')
  else
    s = s:gsub(' ' .. w .. ' ', ' ')
  end
  return s
end

local function trim(s)
  return (tostring(s or ''):gsub('^%s+', ''):gsub('%s+$', ''))
end

local function isSpace(c)
  return c == ' ' or c == '\t' or c == '\n' or c == '\r'
end

-- Bersihkan judul YouTube. Kata "noise" dibuang, kata versi (live/remix)
-- tetap disimpan sebagai teks biasa supaya ikut membantu pencocokan.
local function clean(s)
  if not s then return '' end
  s = tostring(s):lower():gsub('[\r\n\t]', ' ')
  s = s:gsub('%b[]', ' '):gsub('%b{}', ' ')
  s = s:gsub('%(([^)]*)%)', function(inner)
    local wrapped = ' ' .. inner .. ' '
    for _, w in ipairs(NOISE) do
      if wrapped:find(' ' .. w .. ' ', 1, true) then return ' ' end
    end
    return ' ' .. inner .. ' '
  end)
  s = s:gsub('|.*$', ' ')
  s = ' ' .. s .. ' '
  for _, w in ipairs(NOISE) do
    s = stripNoise(s, w)
  end
  s = s:gsub('%s+', ' ')
  return trim(s)
end

local function stripFeat(s)
  s = s:gsub('%s+feat%.?%s+.*$', '')
  s = s:gsub('%s+ft%.?%s+.*$', '')
  s = s:gsub('%s+featuring%s+.*$', '')
  return trim(s)
end

local function urlencode(s)
  return (tostring(s or ''):gsub('[^A-Za-z0-9%-_%.~]', function(c)
    return string.format('%%%02X', string.byte(c))
  end))
end

local GENERIC_ARTIST = {
  topic = true, vevo = true, youtube = true, channel = true,
  records = true, official = true, ['sub pop'] = true,
}

-- Channel YouTube sering mengirim "Them & I - Topic" / "X - VEVO".
-- Buang labelnya, tapi simpan nama artisnya.
local function stripChannel(s)
  s = trim(s)
  s = s:gsub('%s*%(%s*[topicvevorchanneloff]+%s*%)%s*$', '')
  s = s:gsub('%s*[%-%–—|]%s*topic%s*$', '')
  s = s:gsub('%s*[%-%–—|]%s*vevo%s*$', '')
  s = s:gsub('%s*[%-%–—|]%s*records?%s*$', '')
  s = s:gsub('%s*[%-%–—|]%s*youtube%s*$', '')
  s = s:gsub('%s*[%-%–—|]%s*channel%s*$', '')
  s = s:gsub('%s*[%-%–—|]%s*official%s*$', '')
  s = s:gsub('^%s*topic%s*[%-%–—|]%s*', '')
  s = s:gsub('^%s*vevo%s*[%-%–—|]%s*', '')
  return trim(s)
end

-- Kunci perbandingan: huruf kecil, & dibaca "and", tanda baca dibuang.
local function normKey(s)
  s = clean(stripChannel(s))
  s = s:gsub('%s*&%s*', ' and ')
  s = s:gsub('%s*%+%s*', ' and ')
  s = s:gsub('[^%w%s]', ' ')
  s = s:gsub('%s+', ' ')
  return trim(s)
end

local function buildQuery(title, artist)
  local qTitle = clean(title)
  local qArtist = stripChannel(clean(artist))
  if GENERIC_ARTIST[qArtist] then qArtist = '' end

  local a, t = qTitle:match('^(.-)%s+[%-%–—]%s+(.+)$')
  if a and t and #a > 1 and #t > 1 then
    local fromTitle = stripChannel(a)
    if qArtist == '' or qArtist == fromTitle then
      qArtist, qTitle = fromTitle, t
    else
      qTitle = t
    end
  elseif qArtist ~= '' then
    local prefix = qArtist .. ' '
    if qTitle:sub(1, #prefix) == prefix then
      qTitle = trim(qTitle:sub(#prefix + 1):gsub('^[%s%-%:%|]+', ''))
    end
  end

  if qArtist == qTitle then qArtist = '' end
  return trim(qTitle), qArtist
end

local function jsonUnescape(s)
  local ph = string.char(1)
  s = s:gsub('\\\\', ph)
  s = s:gsub('\\n', '\n')
  s = s:gsub('\\r', '')
  s = s:gsub('\\t', '\t')
  s = s:gsub('\\"', '"')
  s = s:gsub('\\/', '/')
  s = s:gsub('\\u(%x%x%x%x)', function(h)
    local n = tonumber(h, 16)
    if n and n < 128 then return string.char(n) end
    return '\\u' .. h
  end)
  s = s:gsub(ph, '\\')
  return s
end

-- Ambil nilai field JSON dengan memindai string secara manual.
-- Aman terhadap tanda kutip di dalam lirik dan terhadap newline escapes.
local function getField(obj, key)
  local s = obj:find('"' .. key .. '"', 1, true)
  if not s then return nil end

  local i = s + #key + 2
  while i <= #obj and isSpace(obj:sub(i, i)) do i = i + 1 end
  if obj:sub(i, i) ~= ':' then return nil end
  i = i + 1
  while i <= #obj and isSpace(obj:sub(i, i)) do i = i + 1 end

  if obj:sub(i, i) == '"' then
    i = i + 1
    local j, esc = i, false
    while j <= #obj do
      local c = obj:sub(j, j)
      if esc then
        esc = false
      elseif c == '\\' then
        esc = true
      elseif c == '"' then
        break
      end
      j = j + 1
    end
    return jsonUnescape(obj:sub(i, j - 1))
  end

  local j = i
  while j <= #obj and obj:sub(j, j) ~= ',' and obj:sub(j, j) ~= '}' do
    j = j + 1
  end
  return trim(obj:sub(i, j - 1))
end

local function splitObjects(body)
  local out = {}
  local i, n = 1, #body
  while i <= n do
    local start = body:find('{', i, true)
    if not start then break end

    local depth, inStr, esc, finish = 0, false, false, nil
    for j = start, n do
      local c = body:sub(j, j)
      if inStr then
        if esc then
          esc = false
        elseif c == '\\' then
          esc = true
        elseif c == '"' then
          inStr = false
        end
      else
        if c == '"' then
          inStr = true
        elseif c == '{' then
          depth = depth + 1
        elseif c == '}' then
          depth = depth - 1
          if depth == 0 then
            finish = j
            break
          end
        end
      end
    end

    if not finish then break end
    out[#out + 1] = body:sub(start, finish)
    i = finish + 1
  end
  return out
end

-- Parse LRC yang SUDAH di-unescape menjadi {time, text}.
local function parseLRC(raw)
  if not raw or raw == '' then return {} end
  local out = {}

  for line in tostring(raw):gmatch('[^\r\n]+') do
    local times = {}
    for mm, ss, frac in line:gmatch('%[(%d+):(%d+)[%.:](%d+)%]') do
      local den = (#frac == 2) and 100 or 1000
      times[#times + 1] = tonumber(mm) * 60 + tonumber(ss) + tonumber(frac) / den
    end

    if #times > 0 then
      local text = line:gsub('%[%d+:%d+[%.:]%d+%]', '')
      text = text:gsub('<[^>]+>', '')
      text = trim(text)
      if text ~= '' then
        for _, t in ipairs(times) do
          out[#out + 1] = { time = t, text = text }
        end
      end
    end
  end

  table.sort(out, function(x, y) return x.time < y.time end)

  local unique, last = {}, -1
  for _, v in ipairs(out) do
    if v.time - last > 0.01 then
      unique[#unique + 1] = v
      last = v.time
    end
  end
  return unique
end

-- Koreksi manual untuk lagu yang transkripsi LRCLIB-nya meleset.
-- Teks di bawah mengikuti Genius, timing tetap memakai LRC LRCLIB yang benar.
local GENIUS_OVERRIDES = {
  ['one night|them and i'] = {
    source = 'Genius',
    lrc = [[
[00:33.68] Love forged, owned, and borrowed
[00:43.26] Will you kiss me like this tomorrow?
[00:52.68] No matter how I fill this space
[01:01.75] This hole, it wears the mask of sorrow
[01:11.53] And I hate being looked at without being seen
[01:16.42] Undress me with your eyes until my soul's all that remains
[01:21.29] And I hate having no one to turn to while I sleep
[01:25.98] So I'll give you all you ask for if you hold me while I dream
[02:11.84] Well I hate being looked at without being seen
[02:16.46] Undress me with your eyes until my soul's all that remains
[02:21.35] And I hate having no one to turn to while I sleep
[02:25.95] So I'll give you all you ask for if you hold me while I dream
[02:30.81] Love forged, owned, and borrowed (I'll hold you)
[02:40.62] Will you kiss me like this tomorrow? (There's no warmth in this touch)
    ]],
  },
}

local function findOverride(title, artist)
  return GENIUS_OVERRIDES[normKey(title) .. '|' .. normKey(artist)]
end

local function plainToLines(text)
  local out = {}
  for line in tostring(text or ''):gmatch('[^\r\n]+') do
    local t = trim(line):gsub('^[♪%s]+', '')
    if t ~= '' and not t:match('^%[%d+:%d+') then
      out[#out + 1] = { text = t }
    end
  end
  return out
end

local function scoreCandidate(name, artist, dur, hasSynced)
  local score = 0
  if hasSynced then score = score + 1000 end
  if duration > 0 and dur > 0 then
    score = score + math.max(0, 200 - math.abs(dur - duration) * 20)
  end

  local n, a = normKey(name), normKey(artist)
  local qt = normKey(queryTitle ~= '' and queryTitle or rawTitle)
  local qa = normKey(queryArtist ~= '' and queryArtist or rawArtist)

  if qt ~= '' and (n:find(qt, 1, true) or qt:find(n, 1, true)) then
    score = score + 40
  end
  -- Artis lebih menentukan daripada judul yang umum ("One Night", dll).
  if qa ~= '' then
    if a:find(qa, 1, true) then
      score = score + 150
    else
      score = score - 400
    end
  end
  return score
end

local function parseLRCLIB(body)
  local best, plain = nil, nil
  for _, obj in ipairs(splitObjects(body)) do
    local syn = getField(obj, 'syncedLyrics')
    local rawPlain = getField(obj, 'plainLyrics')
    local parsed = syn and parseLRC(syn) or {}
    local name = getField(obj, 'trackName') or getField(obj, 'name') or ''
    local artist = getField(obj, 'artistName') or ''
    local dur = tonumber(getField(obj, 'duration')) or 0
    local instrumental = getField(obj, 'instrumental') == 'true'
    local sc = scoreCandidate(name, artist, dur, #parsed > 0)
    if instrumental then sc = sc - 120 end

    if rawPlain and rawPlain ~= '' and rawPlain ~= 'null' then
      local pl = plainToLines(jsonUnescape(rawPlain))
      if #pl > 0 and (not plain or sc > plain.score) then
        plain = { lines = pl, score = sc }
      end
    end
    if #parsed > 0 and (not best or sc > best.score) then
      best = { lines = parsed, score = sc }
    end
  end
  return best, plain
end

local function extractDescriptionLyrics(desc)
  local text = tostring(desc or ''):gsub('\r', '')
  local lower = text:lower()
  local s = lower:find('lyrics%s*:', 1)
  if not s then return '' end

  local eol = text:find('\n', s, true) or #text
  local tail = text:sub(eol + 1)
  local out, blanks = {}, 0

  for line in tail:gmatch('[^\n]+') do
    local t = trim(line)
    local lt = t:lower()
    if lt:find('http', 1, true) or lt:find('www.', 1, true)
       or lt:find('subscribe', 1, true) or lt:find('follow', 1, true)
       or lt:find('connect with', 1, true) or lt:find('credits', 1, true)
       or lt:find('copyright', 1, true) or lt:find('////', 1, true) then
      if #out > 3 then break end
      blanks = blanks + 1
      if blanks > 3 then break end
    elseif t == '' then
      blanks = blanks + 1
      if blanks > 2 and #out > 3 then break end
    else
      blanks = 0
      out[#out + 1] = t
    end
  end

  if #out < 3 then return '' end
  return table.concat(out, '\n')
end

local function addRequest(list, kind, url, seen)
  if not url or url == '' or seen[url] then return end
  seen[url] = true
  list[#list + 1] = { kind = kind, url = url }
end

local function buildQueue(title, artist, dur)
  local list, seen = {}, {}
  local t, a = urlencode(title), urlencode(artist)
  local full = title .. (artist ~= '' and ' ' .. artist or '')
  local short = stripFeat(title)
  local shortFull = short .. (artist ~= '' and ' ' .. artist or '')
  local base = 'https://lrclib.net/api/'

  if artist ~= '' then
    addRequest(list, 'lrclib', base .. 'get?track_name=' .. t .. '&artist_name=' .. a
      .. (dur > 0 and dur <= 3600 and ('&duration=' .. dur) or ''), seen)
    addRequest(list, 'lrclib', base .. 'get?track_name=' .. t .. '&artist_name=' .. a, seen)
    addRequest(list, 'lrclib', base .. 'search?track_name=' .. t .. '&artist_name=' .. a, seen)
  end

  if full ~= '' then addRequest(list, 'lrclib', base .. 'search?q=' .. urlencode(full), seen) end
  if shortFull ~= '' and shortFull ~= full then addRequest(list, 'lrclib', base .. 'search?q=' .. urlencode(shortFull), seen) end

  if artist ~= '' and title ~= '' then
    addRequest(list, 'ovh', 'https://api.lyrics.ovh/v1/' .. a .. '/' .. t, seen)
  end
  if full ~= '' then
    addRequest(list, 'ytid', 'https://www.youtube.com/results?search_query='
      .. urlencode(full .. ' lyrics'), seen)
  end
  return list
end

local function regexFor(kind)
  if kind == 'ytid' then
    return '(?s)"videoId":"([A-Za-z0-9_-]{11})"'
  elseif kind == 'ytdesc' then
    return '(?s)"shortDescription":"(([^"\\\\]|\\\\.)*)"'
  end
  return '(?s)(.*)'
end

local function applyRequest(req)
  SKIN:Bang('!SetOption', 'mApi', 'RegExp', regexFor(req.kind))
  SKIN:Bang('!CommandMeasure', 'mApi', 'Reset')
  SKIN:Bang('!SetOption', 'mApi', 'URL', req.url)
  SKIN:Bang('!CommandMeasure', 'mApi', 'Update')
end

local function finishLyrics(found, isUnsynced)
  lines = found or {}
  unsynced = isUnsynced and #lines > 0
  missing = #lines == 0
  cache[pendingKey] = { lines = lines, unsynced = unsynced, missing = missing }
  queue, queueIdx, pendingKey, bestPlain = {}, 0, '', nil
  lastIdx = -1
  paint()
end

local function nextRequest()
  queueIdx = queueIdx + 1
  if queue[queueIdx] and queue[queueIdx].kind == 'ovh' and bestPlain then
    finishLyrics(bestPlain.lines, true)
    return
  end
  if queueIdx > #queue then
    if bestPlain then
      finishLyrics(bestPlain.lines, true)
    else
      finishLyrics({}, false)
    end
    return
  end
  applyRequest(queue[queueIdx])
end

local function startFetch(key)
  local title, artist = buildQuery(rawTitle, rawArtist)
  queryTitle, queryArtist = title, artist

  if title == '' then
    finishLyrics({}, false)
    return
  end

  local override = findOverride(title, artist)
  if override then
    local fixed = parseLRC(override.lrc)
    if #fixed > 0 then
      pendingKey = key
      finishLyrics(fixed, false)
      return
    end
  end

  queue = buildQueue(title, artist, duration)
  queueIdx = 0
  pendingKey = key
  bestPlain = nil
  nextRequest()
end

-- Dipanggil oleh FinishAction / error action WebParser.
function OnFetchDone()
  if pendingKey == '' or pendingKey ~= currentKey then return end
  local req = queue[queueIdx]
  if not req then return end
  local body = mApi:GetStringValue() or ''

  if req.kind == 'lrclib' then
    local best, plain = parseLRCLIB(body)
    if plain and (not bestPlain or plain.score > bestPlain.score) then bestPlain = plain end
    if best then
      finishLyrics(best.lines, false)
      return
    end
  elseif req.kind == 'ovh' then
    local v = getField(body, 'lyrics')
    if v and v ~= '' and v ~= 'null' then
      local pl = plainToLines(jsonUnescape(v))
      if #pl > 0 then
        finishLyrics(pl, true)
        return
      end
    end
  elseif req.kind == 'ytid' then
    local id = body:match('"videoId":"([A-Za-z0-9_-]+)"')
    if id and #id == 11 then
      table.insert(queue, queueIdx + 1, {
        kind = 'ytdesc',
        url = 'https://www.youtube.com/watch?v=' .. id,
      })
    end
  elseif req.kind == 'ytdesc' then
    local lyricText = extractDescriptionLyrics(jsonUnescape(body))
    if lyricText ~= '' then
      finishLyrics(plainToLines(lyricText), true)
      return
    end
  end

  nextRequest()
end

local function setOpt(name, opt, value)
  local ck = name .. '|' .. opt
  if lastGeom[ck] ~= value then
    SKIN:Bang('!SetOption', name, opt, tostring(value))
    lastGeom[ck] = value
  end
end

local function setLine(name, text)
  setOpt(name, 'Text', text or '')
end

local function animateMeters()
  local t = 0
  if animStart > 0 then
    t = math.max(0, math.min(1, (os.clock() - animStart) / ANIM_DUR))
  end
  local e = 1 - (1 - t) ^ 3

  for name, cfg in pairs(meterCfg) do
    local y = math.floor(cfg.y + cfg.off * (1 - e) + 0.5)
    local alpha = math.floor(cfg.a0 + (cfg.a1 - cfg.a0) * e + 0.5)
    local c = cfg.color or activeColor
    setOpt(name, 'Y', y)
    setOpt(name, 'FontColor', c.r .. ',' .. c.g .. ',' .. c.b .. ',' .. alpha)
  end
end

-- Isi warna bergaya karaoke pada baris aktif. Gradient 180 = kiri ke kanan.
-- Dua stop berdekatan di batas progress bikin transisi tajam tapi tetap halus.
local function applyFill(progress)
  if not fillEnabled then
    setOpt('MeterActive', 'InlineSetting', 'None')
    return
  end
  if not fillColor or not activeColor then return end
  if not progress or progress <= 0 then
    setOpt('MeterActive', 'InlineSetting', 'None')
    return
  end

  local p = math.max(0, math.min(0.999, progress))
  local p2 = math.min(0.9999, p + 0.004)
  local fill = fillColor.r .. ',' .. fillColor.g .. ',' .. fillColor.b .. ',' .. fillColor.a
  local base = activeColor.r .. ',' .. activeColor.g .. ',' .. activeColor.b .. ',' .. activeColor.a
  local setting = 'GradientColor | 180 | '
    .. fill .. ' ; 0.0 | '
    .. fill .. ' ; ' .. string.format('%.3f', p) .. ' | '
    .. base .. ' ; ' .. string.format('%.4f', p2) .. ' | '
    .. base .. ' ; 1.0'
  setOpt('MeterActive', 'InlineSetting', setting)
end

local function show(prev, active, nextLine, badge, progress)
  setLine('MeterPrev', prev)
  setLine('MeterActive', active)
  setLine('MeterNext', nextLine)
  setLine('MeterBadge', badge)
  applyFill(progress or 0)
end

function paint()
  local status = tonumber(mStatus and mStatus:GetValue() or 0) or 0
  if status == 0 or rawTitle == '' then
    show('', 'Menunggu lagu di YouTube...', 'Pastikan ekstensi WebNowPlaying aktif', '', 0)
    animStart = -ANIM_DUR
    animateMeters()
    return
  end

  if #lines == 0 then
    if missing then
      show('', rawTitle, '♪ lirik tidak ditemukan', 'not found', 0)
    else
      show('', rawTitle, 'Mencari lirik...', '', 0)
    end
    animateMeters()
    return
  end

  local rawPos = tonumber(mPosition and mPosition:GetValue() or 0) or 0
  if rawPos ~= lastRawPos then
    lastRawPos, lastPosClock = rawPos, os.clock()
  end
  local state = tonumber(mState and mState:GetValue() or 0) or 0
  local pos = rawPos
  if state == 1 and lastRawPos > 0 then
    pos = lastRawPos + (os.clock() - lastPosClock)
    if duration > 0 and pos > duration then pos = rawPos end
  end
  pos = pos + offset
  local idx

  if unsynced then
    local dur = duration > 0 and duration or 1
    local ratio = math.max(0, math.min(0.999, pos / dur))
    idx = math.floor(ratio * #lines) + 1
  else
    idx = 0
    for i = 1, #lines do
      if lines[i].time <= pos then idx = i else break end
    end
    if idx == 0 then idx = 1 end
  end

  if idx ~= lastIdx then
    animStart = os.clock()
    lastIdx = idx
  end

  local active = lines[idx] and lines[idx].text or ''
  local prev   = (idx > 1) and lines[idx - 1].text or ''
  local nxt    = lines[idx + 1] and lines[idx + 1].text or ''

  local progress
  if unsynced then
    local dur = duration > 0 and duration or 1
    local per = dur / #lines
    local start = (idx - 1) * per
    progress = (pos - start) / per
  else
    local start = lines[idx].time
    local ending = lines[idx + 1] and lines[idx + 1].time
      or ((duration > 0 and duration > start) and duration or start + 4)
    if ending <= start then ending = start + 3 end
    progress = (pos - start) / (ending - start)
  end
  progress = math.max(0, math.min(1, progress))

  show(prev, active, nxt, unsynced and 'plain · auto' or '', progress)
  animateMeters()
end

function Update()
  local status = tonumber(mStatus and mStatus:GetValue() or 0) or 0
  if status == 0 then
    if currentKey ~= '' then
      currentKey, rawTitle, rawArtist = '', '', ''
      lines, queue, queueIdx, pendingKey, bestPlain = {}, {}, 0, '', nil
      unsynced, missing, lastIdx, animStart = false, false, -1, 0
    end
    paint()
    return
  end

  local title = mTitle and mTitle:GetStringValue() or ''
  local artist = mArtist and mArtist:GetStringValue() or ''
  local dur = tonumber(mDuration and mDuration:GetValue() or 0) or 0
  dur = math.floor(dur + 0.5)
  if trim(title) == '' then
    paint()
    return
  end

  local key = title .. '\n' .. artist .. '\n' .. dur
  if key ~= currentKey then
    currentKey = key
    rawTitle, rawArtist, duration = title, artist, dur
    lastIdx, animStart = -1, 0
    unsynced, missing = false, false

    local hit = cache[key]
    if hit then
      lines, unsynced, missing = hit.lines, hit.unsynced, hit.missing
      queue, queueIdx, pendingKey, bestPlain = {}, 0, '', nil
    else
      lines = {}
      startFetch(key)
    end
  end

  paint()
end

-- ---------------------------------------------------------------------------
-- Pengaturan ukuran dari hover UI / context menu.
-- ---------------------------------------------------------------------------
local PRESETS = {
  small    = { w = 420, pad = 5, side = 11, active = 17 },
  medium   = { w = 560, pad = 6, side = 13, active = 21 },
  big      = { w = 760, pad = 8, side = 16, active = 26 },
  vertical = { w = 240, pad = 6, side = 12, active = 18 },
}

local function clampNum(v, lo, hi, fallback)
  v = tonumber(v) or fallback
  return math.max(lo, math.min(hi, math.floor(v + 0.5)))
end

local function writeSkinVars(values)
  local path = (SKIN:GetVariable('CURRENTPATH', '') or '') .. 'MinimalLyrics.ini'
  for k, v in pairs(values) do
    SKIN:Bang('!WriteKeyValue', 'Variables', k, tostring(v), path)
  end
  SKIN:Bang('!Refresh')
end

function ApplyPreset(name)
  local p = PRESETS[tostring(name or ''):lower()]
  if not p then return end
  writeSkinVars({ SkinW = p.w, SkinPad = p.pad,
                  FontSizeSide = p.side, FontSizeActive = p.active })
end

function AdjustSize(dw, da)
  local w = clampNum(SKIN:GetVariable('SkinW', '560'), 240, 1400, 560)
  local side = clampNum(SKIN:GetVariable('FontSizeSide', '13'), 9, 28, 13)
  local active = clampNum(SKIN:GetVariable('FontSizeActive', '21'), 12, 48, 21)
  local pad = clampNum(SKIN:GetVariable('SkinPad', '6'), 2, 16, 6)

  dw = tonumber(dw) or 0
  da = tonumber(da) or 0
  w = clampNum(w + dw, 240, 1400, 560)
  if da ~= 0 then
    active = clampNum(active + da, 12, 48, 21)
    side = clampNum(side + (da > 0 and 1 or -1), 9, 28, 13)
    pad = clampNum(pad + (da > 0 and 0.5 or -0.5), 2, 16, 6)
  end

  writeSkinVars({ SkinW = w, SkinPad = pad,
                  FontSizeSide = side, FontSizeActive = active })
end
