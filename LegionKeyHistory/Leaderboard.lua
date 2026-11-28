local H=LegionKeyHistory
-- Lowercase A-Z only, exactly like update_leaderboard.py, so name keys never depend on the
-- client's locale (a locale-aware lower() can rewrite the bytes of accented letters).
local function lowerASCII(s) return (s:gsub('[A-Z]',string.lower)) end
-- Pixels the applicant Role column gives to Name (role icons shrink from 18px to 14px).
local ROLE_TRIM=18
-- Leaderboard-file roles and class ids as recorded runs store them.
local FILE_ROLES={tank='TANK',healer='HEALER',dps='DAMAGER'}
local classes={'WARRIOR','PALADIN','HUNTER','ROGUE','PRIEST','DEATHKNIGHT','SHAMAN','MAGE','WARLOCK','MONK','DRUID','DEMONHUNTER'}
local dungeonIDs={[197]='eoa',[198]='dht',[199]='brh',[200]='hov',[206]='nl',[207]='votw',[208]='mos',[209]='arc',[210]='cos'}
function H:SameSnapshotRun(a,b)
 if a.id==b.id then return true end
 if a.status~='completed' or a.mapID~=b.mapID or a.level~=b.level then return false end
 if not a.duration or math.abs(a.duration-b.duration)>2 or not a.endedAt or math.abs(a.endedAt-b.endedAt)>120 then return false end
 local names={};for _,m in ipairs(a.members or {}) do local key=self:ScoreKey(m.name);if key then names[key]=true end end
 local matched=0;for _,m in ipairs(b.members or {}) do if names[self:ScoreKey(m.name)] then matched=matched+1 end end
 return matched>=3
end
-- The run history ("map|level|ms|stamp|[score|]affixes|party" per line) is read in place: a
-- match anchored at a line's start, instead of copying every line of the 3-4 MB text.
-- Returns map, level, ms, stamp, affixes, party, the position of the line's end, and the score.
local function fieldsAt(s,init)
 local map,level,ms,stamp,a,b,stop=s:match('^(%d+)|(%d+)|(%d+)|(%d+)|([^|\n]*)|([^|\n]*)()',init)
 local score,aff,party
 if map and s:byte(stop)==124 then
  if a:find('^[%d.]+$') then score,aff=a,b;party,stop=s:match('^|([^|\n]*)()',stop) else map=nil end
 elseif map then aff,party=a,b end
 if not map or (stop<=#s and s:byte(stop)~=10) then return nil,nil,nil,nil,nil,nil,s:find('\n',init,true) or #s+1 end
 return map,level,ms,stamp,aff,party,stop,score
end
H.HistoryFieldsAt=fieldsAt
-- Calls fn(lineStart) for each history line with this leaderboard row in its group. Rosters are
-- the only "row:spec" pairs on a line, so one plain search for "row:" finds them; a hit only
-- counts after "|" or "," (not "177:" for row 77).
local function eachRowLine(s,row,fn)
 local needle=row..':';local byte=string.byte;local init=1
 while true do
  local pos=s:find(needle,init,true);if not pos then return end
  local before=byte(s,pos-1)
  if before==124 or before==44 then
   local start=pos;while start>1 and byte(s,start-1)~=10 do start=start-1 end
   fn(start)
   init=s:find('\n',pos,true) or #s+1
  else init=pos+1 end
 end
end
-- rows (optional): only runs with one of these leaderboard rows in the group. Rosters are the
-- only "row:spec" pairs on a line, so a plain search skips other runs without parsing them.
function H:SnapshotRuns(data,rows)
 return coroutine.wrap(function()
  if data.historyText then
   local s=data.historyText
   local function yieldRun(init)
    local map,level,ms,stamp,aff,party,stop,score=fieldsAt(s,init)
    if map then
     local roster,affixes={},{}
     if data.names then for row,spec in party:gmatch('(%d+):?(%d*)') do roster[#roster+1]={tonumber(row),tonumber(spec)} end
     else for p in party:gmatch('(%d+):(%d+)') do roster[#roster+1]={tonumber(p)+1} end end
     for a in aff:gmatch('%d+') do affixes[#affixes+1]=tonumber(a) end
     coroutine.yield(data.historyMaps[tonumber(map)],{tonumber(level),tonumber(ms),tonumber(stamp),tonumber(score or 0),affixes,roster})
    end
    return stop
   end
   if rows then
    -- Only these rows' lines, found by search, in file order.
    local starts,seen={},{}
    for _,row in ipairs(rows) do eachRowLine(s,row,function(start) if not seen[start] then seen[start]=true;starts[#starts+1]=start end end) end
    table.sort(starts)
    for _,start in ipairs(starts) do yieldRun(start) end
   else
    local init=1
    while init<=#s do init=yieldRun(init)+1 end
   end
  else
   for _,d in ipairs(data.history or {}) do for _,r in ipairs(d.runs) do
    local roster={};for i,pair in ipairs(r[6]) do roster[i]={pair[1]+1} end
    coroutine.yield(d,{r[1],r[2],r[3],r[4],r[5],roster})
   end end
  end
 end)
end
function H:ImportSnapshot(silent)
 local data=LegionKeyHistoryLeaderboard or {}
 if not (data.historyText or data.history) or not (data.historyPlayers or data.names) then
  if not silent then self.Message('No run history in this file. Run LKH Updater.cmd, then /reload.') end
  return 0,0
 end
 local name,realm=UnitName('player');realm=realm and realm~='' and realm or GetRealmName()
 local me=self:ScoreKey(name,realm);local added,skipped=0,0
 -- This character's leaderboard row(s), so only their own runs are read.
 local rows
 if data.names and data.historyText then
  rows={};local lower=lowerASCII(name)
  for i,key in ipairs(data.names) do
   if key==lower and self:ScoreKey(self:LeaderboardFullName(i,data))==me then rows[#rows+1]=i end
  end
 end
 for d,r in self:SnapshotRuns(data,rows) do
  local mine=false;local members={};local identities={}
  for _,pair in ipairs(r[6]) do
   local full=self:LeaderboardFullName(pair[1],data)
   local spec=data.specs and pair[2] and data.specs[pair[2]]
   if full then local key=self:ScoreKey(full)
    if key==me then mine=true end
    members[#members+1]={name=full,role=spec and FILE_ROLES[spec.role],class=data.classes and classes[data.classes[pair[1]]]};identities[#identities+1]=key
   end
  end
  if mine then
   table.sort(identities)
   local run={id='tauri:'..d.mapID..':'..r[1]..':'..r[3]..':'..r[2]..':'..table.concat(identities,','),mapID=d.mapID,dungeon=d.name,level=r[1],duration=r[2]/1000,endedAt=r[3],timeLimit=d.timer,affixes=r[5],members=members,status='completed',source='Tauri file',owner=name..'-'..realm,ownerGUID=UnitGUID('player'),date=date('%Y-%m-%d %H:%M:%S',r[3])}
   local duplicate=false
   for _,old in ipairs(self.db.runs) do if self:SameSnapshotRun(old,run) then duplicate=true;break end end
   if duplicate then skipped=skipped+1 else
    self:ResolveTimer(run);self.db.runs[#self.db.runs+1]=run;self.index[run.id]=#self.db.runs;self.localScoreCache=nil;added=added+1
   end
  end
 end
 if not silent then self.Message(string.format('%s: imported %d missing runs; skipped %d existing runs. File coverage only.',name,added,skipped)) end
 if added>0 and self.Refresh then self:Refresh() end
 return added,skipped
end
-- After login: add this character's runs from the leaderboard file to the journal and Personal
-- Bests, once per downloaded file, so they never lag behind the scores in tooltips.
function H:AutoImportSnapshot()
 local stamp=LegionKeyHistoryLeaderboard and LegionKeyHistoryLeaderboard.downloaded
 if not stamp or not self.db then return end
 local name,realm=UnitName('player');local key=self:ScoreKey(name,(realm and realm~='') and realm or GetRealmName())
 self.db.importStamps=self.db.importStamps or {}
 if self.db.importStamps[key]==stamp then return end
 local added=self:ImportSnapshot(true)
 self.db.importStamps[key]=stamp
 if added and added>0 then self.Message(string.format('Added %d of your runs from the leaderboard file.',added)) end
end
-- UnitName() gives an empty realm for characters on your own realm; IdentityKey treats it
-- like none. Realm spellings ("[HU] Tauri WoW Server", "Tauri") share one key.
function H:ScoreKey(name,realm)
 return self:IdentityKey(name,realm)
end
-- LeaderboardData.lua keeps one compact row per player (see pack() in update_leaderboard.py).
-- A player's full record is built only when a tooltip or leaderboard row needs it, and the
-- weak cache lets unused records be collected again.
local function realmKey(realm) return H:RealmKey(realm) end
local function decodeBest(text,dungeons)
 local best,slot={},0
 for field in (text..';'):gmatch('([^;]*);') do
  slot=slot+1
  local d=dungeons[slot]
  if d and field~='' then
   local score,level,duration,stamp=field:match('^([^,]+),([^,]+),([^,]+),([^,]+)$')
   best[d.id]={tonumber(score),tonumber(level),tonumber(duration),tonumber(stamp)}
  end
 end
 return best
end
function H:LeaderboardFullName(row,data)
 data=data or LegionKeyHistoryLeaderboard or {}
 if data.names then
  local key=data.names[row];if not key then return nil end
  local display=data.info[row]:match('^([^|]*)|')
  if display=='' then display=key:gsub('^[a-z]',string.upper) end
  return display..'-'..data.realmNames[data.realms[row]]
 end
 local p=data.historyPlayers and data.historyPlayers[row]
 return p and (p[1]..'-'..p[2])
end
function H:LeaderboardPlayer(row)
 local data=LegionKeyHistoryLeaderboard
 if not row or not data or not data.info or not data.info[row] then return nil end
 local cache=data.decoded
 if not cache then cache=setmetatable({},{__mode='v'});data.decoded=cache end
 local p=cache[row];if p then return p end
 -- Version 10 adds the Fortified/Tyrannical field before the specs; version 9 files lack it.
 local display,classRank,roles,best,week,specs=data.info[row]:match('^([^|]*)|([^|]*)|([^|]*)|([^|]*)|([^|]*)|(.*)$')
 if not display then display,classRank,roles,best,specs=data.info[row]:match('^([^|]*)|([^|]*)|([^|]*)|([^|]*)|(.*)$') end
 local key=data.names[row]
 p={name=display~='' and display or (key:gsub('^[a-z]',string.upper)),realm=data.realmNames[data.realms[row]],class=data.classes[row],
  score=data.scores[row],rank=row,classRank=tonumber(classRank),roles={},specs={},best=decodeBest(best,data.dungeons or {})}
 for role,score,rank in roles:gmatch('(%a+)=([%d.]+):(%d+)') do p.roles[role]={score=tonumber(score),rank=tonumber(rank)} end
 -- Best Fortified / Tyrannical key level per dungeon; negative means that run was over time.
 p.weekBest={}
 local slot=0
 for field in ((week or '')..';'):gmatch('([^;]*);') do
  slot=slot+1
  local d=data.dungeons and data.dungeons[slot]
  local fort,tyr=field:match('^(%-?%d*),(%-?%d*)$')
  if d and (fort~='' or tyr~='') and fort then p.weekBest[d.id]={fort=tonumber(fort),tyr=tonumber(tyr)} end
 end
 for spec,score,rank,packed in specs:gmatch('#([^=#]+)=([%d.]+):(%d+):([^#]*)') do
  p.specs[spec]={score=tonumber(score),rank=tonumber(rank),best=packed=='*' and p.best or decodeBest(packed,data.dungeons or {})}
 end
 -- Best Fortified and best Tyrannical key per dungeon (scoreWeeks files, "#!" part; see pack_weeks
 -- in update_leaderboard.py): the shown best key's week type, then the other week type's best key
 -- as score,seconds,stamp (its level is in weekBest). The score adds half of each.
 if data.scoreWeeks then
  p.weekRuns={}
  local slot=0
  for field in ((specs:match('#!([^#]*)') or '')..';'):gmatch('([^;]*);') do
   slot=slot+1
   local d=data.dungeons and data.dungeons[slot]
   local mine,score,duration,stamp=field:match('^([ft])([^,]*),?([^,]*),?([^,]*)$')
   if d and mine and p.best[d.id] then
    local own,other=mine=='f' and 'fort' or 'tyr',mine=='f' and 'tyr' or 'fort'
    local runs={[own]=p.best[d.id]};local w=p.weekBest[d.id]
    if score~='' and w and w[other] then runs[other]={tonumber(score),math.abs(w[other]),tonumber(duration),tonumber(stamp)} end
    p.weekRuns[d.id]=runs
   end
  end
 end
 if data.statsPacked then p.packedStats=specs:match('#~([^#]*)$') or '' end
 cache[row]=p
 return p
end
-- Lowercase name -> row (or a list of rows when the name exists on several realms). The keys
-- are the names array's own strings, so the index adds no string copies.
function H:LeaderboardRow(key)
 local data=LegionKeyHistoryLeaderboard
 if not key or not data or not data.names then return nil end
 if self.scoreIndexData~=data then self.scoreIndex=nil end
 if not self.scoreIndex then
  local index={};self.scoreIndexData=data
  for row,name in ipairs(data.names) do
   local old=index[name]
   if old==nil then index[name]=row elseif type(old)=='number' then index[name]={old,row} else old[#old+1]=row end
  end
  self.scoreIndex=index
 end
 local name,realm=key:match('^(.-)%-([^%-]*)$')
 local hit=name and self.scoreIndex[name]
 if not hit then return nil end
 for _,row in ipairs(type(hit)=='table' and hit or {hit}) do
  if realmKey(data.realmNames[data.realms[row]])==realm then return row end
 end
end
function H:PlayerScore(name,realm)
 local key=self:ScoreKey(name,realm)
 if not key then return nil end
 self:LocalScores()
 return self.localScoreCache[key] or self:LeaderboardPlayer(self:LeaderboardRow(key))
end
-- Snapshot score of a leaderboard row, or its locally improved score.
function H:EffectiveScore(row)
 local p=self.localRows and self.localRows[row]
 return p and p.score or LegionKeyHistoryLeaderboard.scores[row]
end
-- Total clear time (ms) of a player's best runs: on the same score, the faster player ranks higher.
-- With week types (scoreWeeks files), the best Fortified and best Tyrannical keys both count.
local function bestTime(p)
 local total=0
 if p and p.weekRuns then
  for _,runs in pairs(p.weekRuns) do for _,run in pairs(runs) do total=total+math.floor((run[3] or 0)*1000+.5) end end
  return total
 end
 for _,run in pairs(p and p.best or {}) do total=total+math.floor((run[3] or 0)*1000+.5) end
 return total
end
-- Same, for a leaderboard row, counting locally recorded runs.
function H:EffectiveTime(row)
 local p=self.localRows and self.localRows[row]
 if p then return bestTime(p) end
 local data=LegionKeyHistoryLeaderboard
 if data.rowTimes==nil then data.rowTimes={} end
 local t=data.rowTimes[row]
 if not t then t=bestTime(self:LeaderboardPlayer(row));data.rowTimes[row]=t end
 return t
end
-- Overall rank, like the Tauri Achievements site: highest score first, then the lower total clear
-- time of the best runs. Only the same score and time share a rank, and the places they take are
-- skipped (1, 1, 1, 4). Rows are stored in that order, so a tie is the rows just above with the
-- same score and time. Locally recorded runs can lift a player above their snapshot place.
function H:EffectiveRank(row)
 local data=LegionKeyHistoryLeaderboard
 if not row or not data or not data.scores then return nil end
 self:LocalScores()
 if not next(self.localRows) then
  local score=data.scores[row]
  if row==1 or data.scores[row-1]~=score then return row end
  local time,first=self:EffectiveTime(row),row
  while first>1 and data.scores[first-1]==score and self:EffectiveTime(first-1)==time do first=first-1 end
  return first
 end
 local score,time,ahead=self:EffectiveScore(row),nil,0
 for other=1,#data.scores do
  if other~=row then
   local s=self:EffectiveScore(other)
   if s>score then ahead=ahead+1
   elseif s==score then
    time=time or self:EffectiveTime(row)
    if self:EffectiveTime(other)<time then ahead=ahead+1 end
   end
  end
 end
 return ahead+1
end
-- Leaderboard order with locally recorded runs: score, then time (only needed when a locally
-- improved row is involved; snapshot rows are already in that order), then snapshot order.
function H:RanksAbove(a,b)
 local sa,sb=self:EffectiveScore(a),self:EffectiveScore(b)
 if sa~=sb then return sa>sb end
 if self.localRows and (self.localRows[a] or self.localRows[b]) then
  local ta,tb=self:EffectiveTime(a),self:EffectiveTime(b)
  if ta~=tb then return ta<tb end
 end
 return a<b
end
-- Rank to show for a PlayerScore record; nil for characters only seen in local runs.
function H:PlayerRank(p)
 return p and self:EffectiveRank(p.row or (not p.localUpdated and p.rank) or nil)
end
-- Characters whose locally recorded runs beat the snapshot, by score key (localScoreCache) and,
-- for snapshot characters, by leaderboard row (localRows).
-- Like Tauri Achievements (since its PR #330), a dungeon adds half its best Fortified key and half
-- its best Tyrannical key, each half rounded half up to a tenth; the better key has the higher
-- score, then the faster time.
local function pointTenths(score) return math.ceil(math.floor(score*10+.5)/2) end
local function betterRun(run,old)
 return not old or run[1]>old[1] or (run[1]==old[1] and math.floor(run[3]*1000+.5)<math.floor(old[3]*1000+.5))
end
H.KeyPoints=function(_,score) return pointTenths(score)/10 end
-- A key's week type, like the site: its own Fortified (10) or Tyrannical (9) affix, else the week
-- its dungeon was in when it was played (the file's weekSpans, "since:F,since:T,..."), else Fortified.
function H:RunWeek(run)
 for _,id in ipairs(run.affixes or {}) do if id==10 then return 'fort' elseif id==9 then return 'tyr' end end
 local data=LegionKeyHistoryLeaderboard or {}
 local slot;for j,m in ipairs(data.historyMaps or {}) do if m.mapID==run.mapID then slot=j;break end end
 local week,stamp='',run.endedAt or 0
 for since,w in ((slot and data.weekSpans and data.weekSpans[slot]) or ''):gmatch('(%d+):(%a?)') do
  if stamp>=tonumber(since) then week=w else break end
 end
 return week=='T' and 'tyr' or 'fort'
end
function H:LocalScores()
 if not self.localScoreCache then
  self.localScoreCache={}
  local weekly=LegionKeyHistoryLeaderboard and LegionKeyHistoryLeaderboard.scoreWeeks
  for _,run in ipairs(self.db and self.db.runs or {}) do
   local score=self:RunScore(run)
   if score then
    local id=dungeonIDs[run.mapID];local entry={score,run.level,run.duration,run.endedAt or 0};local week=weekly and self:RunWeek(run)
    for _,m in ipairs(run.members or {}) do
     local key=self:ScoreKey(m.name)
     if key then
      local p=self.localScoreCache[key] or self:LeaderboardPlayer(self:LeaderboardRow(key))
      local improves
      if weekly then improves=not p or betterRun(entry,p.weekRuns and p.weekRuns[id] and p.weekRuns[id][week])
      else improves=not p or not p.best[id] or score>p.best[id][1] end
      if improves then
       if not p or not p.localUpdated then
        local copy={partial=not p,name=m.name}
        if p then for k,v in pairs(p) do copy[k]=v end end
        copy.best,copy.weekBest,copy.weekRuns={},{},weekly and {} or nil
        if p then
         for k,v in pairs(p.best) do copy.best[k]=v end
         for k,v in pairs(p.weekBest or {}) do copy.weekBest[k]={fort=v.fort,tyr=v.tyr} end
         if weekly then for k,v in pairs(p.weekRuns or {}) do copy.weekRuns[k]={fort=v.fort,tyr=v.tyr} end end
        end
        copy.localUpdated=true;copy.tooltipRows=nil;p=copy;self.localScoreCache[key]=p
       end
       if weekly then
        local runs=p.weekRuns[id] or {};p.weekRuns[id]=runs;runs[week]=entry
        local f,t=runs.fort,runs.tyr
        p.best[id]=(f and t and betterRun(t,f) and t) or f or t
        -- The tooltip's Fortified / Tyrannical key levels (negative when over time).
        local w=p.weekBest[id] or {};p.weekBest[id]=w
        w[week]=(run.timeLimit and run.duration>run.timeLimit) and -run.level or run.level
       else p.best[id]=entry end
      end
     end
    end
   end
  end
  self.localRows={}
  for _,p in pairs(self.localScoreCache) do if p.localUpdated then
   if p.weekRuns then
    local tenths=0
    for _,runs in pairs(p.weekRuns) do for _,r in pairs(runs) do tenths=tenths+pointTenths(r[1]) end end
    p.score=tenths/10
   else local total=0;for _,v in pairs(p.best) do total=total+v[1] end;p.score=math.floor(total*10+.5)/10 end
   if not p.partial and p.rank then p.row=p.rank;self.localRows[p.row]=p end
  end end
 end
 return self.localScoreCache
end

-- Keys of +17 and higher finished before Tauri's fixes of 9 November 2026 (13:35 UTC) that used the
-- bugs those fixes closed count for nothing, like on Tauri Achievements (MythicPlusInvalidRuns.cs).
-- Runs record class tokens and roles, not specs: a Monk tank is a Brewmaster.
local INVALID_FROM_LEVEL,FIXES_WENT_LIVE=17,1794231300
local function anyMember(run,test)
 for _,m in ipairs(run.members or {}) do if test(m) then return true end end
 return false
end
local function isClass(class) return function(m) return m.class==class end end
local function isBrewmaster(m) return m.class=='MONK' and m.role=='TANK' end
-- The leaderboard file's invalid runs ("mapID|level|ms|stamp|Name-Realm,...|reason" per line), by
-- "mapID:level", read once per file. They catch journal runs without classes (combat log imports).
local function invalidFileRuns()
 local data=LegionKeyHistoryLeaderboard
 if not data or not data.invalidText then return nil end
 if data.invalidRuns then return data.invalidRuns end
 local byKey={}
 for map,level,ms,stamp,names,reason in data.invalidText:gmatch('(%d+)|(%d+)|(%d+)|(%d+)|([^|\n]*)|([^\n]*)') do
  local entry={id='invalid:'..map..':'..level..':'..stamp,mapID=tonumber(map),level=tonumber(level),duration=tonumber(ms)/1000,endedAt=tonumber(stamp),members={},reason=reason}
  for name in names:gmatch('[^,]+') do entry.members[#entry.members+1]={name=name} end
  local key=map..':'..level;byKey[key]=byKey[key] or {};table.insert(byKey[key],entry)
 end
 data.invalidRuns=byKey
 return byKey
end
function H:InvalidRunReason(run)
 if not run or (run.level or 0)<INVALID_FROM_LEVEL or (run.endedAt or 0)>=FIXES_WENT_LIVE then return nil end
 local id=dungeonIDs[run.mapID]
 local reason
 if id=='brh' and anyMember(run,isClass('DEATHKNIGHT')) then reason='Black Rook Hold +17 or higher with a Death Knight'
 elseif (id=='votw' or id=='cos' or id=='dht') and anyMember(run,isClass('WARLOCK')) then reason='Vault of the Wardens, Court of Stars or Darkheart Thicket +17 or higher with a Warlock'
 elseif anyMember(run,isBrewmaster) then reason='+17 or higher with a Brewmaster Monk'
 elseif id=='cos' then reason='Court of Stars +17 or higher' end
 if reason then return reason..', before the 9 November fixes' end
 local listed=invalidFileRuns()
 for _,entry in ipairs(listed and listed[run.mapID..':'..run.level] or {}) do
  if self:SameSnapshotRun(run,entry) then return entry.reason end
 end
 return nil
end
function H:RunScore(run)
 if not run or not dungeonIDs[run.mapID] or run.status~='completed' or self:InvalidRunReason(run) then return nil end
 self:ResolveTimer(run)
 local limit=run.timeLimit;local duration=run.duration;local level=run.level
 if not limit or limit<=0 or not duration or duration<=0 or not level then return nil end
 -- More than 40% over the timer scores 0 (like Tauri Achievements); exactly 40% over still
 -- scores. Whole milliseconds are compared so rounding can't move the boundary.
 if math.floor(duration*1000+.5)>limit*1400 then return 0 end
 local ratio=duration/limit
 local score=ratio<=1 and (50+7.5*level+12.5*(1-ratio)) or (50+7.5*(level-1)-20*(ratio-1))
 return math.floor(math.max(0,score)*10+.5)/10
end
-- Your score with your locally recorded keys (LocalScores folds them in), your best key's score
-- per dungeon, and your PlayerScore record.
function H:PersonalScore()
 local p=self:PlayerScore(UnitName('player'));local best={}
 if p then for id,b in pairs(p.best) do best[id]=b[1] end end
 return p and p.score or 0,best,p
end
-- Legion dungeons drop "(Mythic Keystone)" and "(Mythic)": "Darkheart Thicket (Mythic)" ->
-- "Darkheart Thicket". Older dungeons keep theirs ("Lost City of the Tol'vir (Heroic)").
local LEGION_DUNGEONS={'Assault on Violet Hold','Return to Karazhan','Cathedral of Eternal Night','Seat of the Triumvirate'}
local function isLegionDungeon(name)
 name=name:lower()
 for _,d in ipairs((LegionKeyHistoryLeaderboard or {}).dungeons or {}) do if name:find(d.name:lower(),1,true)==1 then return true end end
 for _,d in ipairs(LEGION_DUNGEONS) do if name:find(d:lower(),1,true)==1 then return true end end
 return false
end
function H:CleanActivityName(name)
 name=tostring(name or '')
 local base=name:match('^(.-)%s*%(Mythic Keystone%)%s*$') or name:match('^(.-)%s*%(Mythic%)%s*$')
 if base and isLegionDungeon(base) then return base end
 return name
end
-- Writes a group finder search row (also the preview in settings) in the chosen style:
--   leaderTop   "M7 VOTW - Leader 1008" over the dungeon name
--   dungeonTop  "M7 VOTW - Vault of the Wardens" (or the short name when that does not fit)
--               over "Leader 1008"
--   plain       the group title over the dungeon name
-- faded: delisted or finished rows, kept in Blizzard's grey. score: fixed score for previews.
-- class: the leader's class token (e.g. 'PALADIN'); the name is shown in its colour.
function H:FormatSearchRow(nameText,activityText,title,activityName,short,leader,width,faded,score,class)
 title=tostring(title or '');local dungeon=self:CleanActivityName(activityName)
 local style=self.settings.searchStyle
 local leaderText
 if leader and style~='plain' then
  if not score then local p=self:PlayerScore(leader);score=p and p.score end
  local _,_,_,hex=self:ScoreColor(score)
  local c=class and RAID_CLASS_COLORS and RAID_CLASS_COLORS[class]
  local nameHex=c and string.format('|cff%02x%02x%02x',c.r*255,c.g*255,c.b*255) or '|cffffffff'
  leaderText=faded and (leader..' '..self:FormatScore(score)) or (nameHex..leader..'|r '..hex..self:FormatScore(score)..'|r')
 end
 local sep=faded and ' - ' or '|cff666666 - |r'
 -- One line only: a wrapped top line would run into the dungeon line below it.
 if nameText.SetWordWrap then nameText:SetWordWrap(false) end
 local function fits(text) nameText:SetWidth(0);nameText:SetText(text);return (nameText:GetStringWidth() or 0)<=width end
 -- Group title plus an extra part; when it does not fit, the title is shortened so the extra
 -- part (leader and score, or dungeon) stays readable.
 local function fitTitle(extra)
  if fits(title..sep..extra) then return true end
  for n=#title-1,1,-1 do
   if fits(title:sub(1,n)..'...'..sep..extra) then return true end
  end
  return false
 end
 local second=dungeon
 if style=='dungeonTop' and dungeon~='' then
  local full=faded and dungeon or ('|cffa8a8a8'..dungeon..'|r')
  if not fits(title..sep..full) and short then fitTitle(faded and short or ('|cffa8a8a8'..short..'|r')) end
  second=leaderText or ''
 elseif style=='leaderTop' and leaderText then
  fitTitle(leaderText)
 else
  fits(title)
 end
 -- Anything still too long ends in "..." instead of running under the role icons.
 if (nameText:GetStringWidth() or 0)>width then nameText:SetWidth(width) end
 activityText:SetText(second)
end
function H:TooltipDungeon(activityID)
 if not activityID or not C_LFGList.GetActivityInfo then return end
 local activity=C_LFGList.GetActivityInfo(activityID)
 if type(activity)~='string' then return end
 for _,d in ipairs((LegionKeyHistoryLeaderboard or {}).dungeons or {}) do if activity:lower():find(d.name:lower(),1,true) then return d.id end end
end
-- A best run that went over the dungeon's timer (j-th dungeon of the file): shown in grey.
function H:OverTime(j,b)
 local timer=self:DungeonTimer(j)
 return b~=nil and timer~=nil and timer>0 and b[3]>timer
end
local function grey(text,on) return on and ('|cff7a7a7a'..text..'|r') or text end
-- A key with one gold "+" per chest, like Raider.IO's "++10": the pluses sit in front, so the
-- levels stay right-aligned in their column. Grey with a single "+" when it was over time.
local function starKey(level,upgrades,late)
 if late then return grey('+'..level,true) end
 return '|cffffc400'..string.rep('+',math.max(1,upgrades or 0))..'|r'..level
end
-- The same key text for other windows (the group window).
function H:GoldKey(level,upgrades,late) return starKey(level,upgrades,late) end
-- A dungeon row's columns: the key, then its time and score when the settings show them.
function H:DungeonRowParts(j,b)
 local late=self:OverTime(j,b)
 local time,score=self.settings.tipDungeonTime~=false,self.settings.tipDungeonScore~=false
 local parts={starKey(b[2],self:KeyUpgrades(b[3],self:DungeonTimer(j)),late)}
 if time then parts[#parts+1]=grey(self:Clock(b[3]),late) end
 if time and score then parts[#parts+1]=late and '|cff7a7a7a|||r' or '|' end
 if score then parts[#parts+1]=grey(string.format('%.1f IO',b[1]),late) end
 return parts
end
function H:PrepareScoreTooltip(p)
 local mode=(self.settings.tipDungeonTime~=false and 't' or '')..(self.settings.tipDungeonScore~=false and 's' or '')
 if not p or (p.tooltipRows and p.tooltipRowsMode==mode) then return end
 if not p.tooltipRows then
  self.tooltipCacheQueue=self.tooltipCacheQueue or {}
  local queue=self.tooltipCacheQueue
  queue[#queue+1]=p
  if #queue>128 then local old=table.remove(queue,1);old.tooltipRows=nil end
 end
 p.tooltipRows={};p.tooltipRowsMode=mode
 for j,d in ipairs((LegionKeyHistoryLeaderboard or {}).dungeons or {}) do
  local b=p.best[d.id]
  p.tooltipRows[d.id]=b and table.concat(self:DungeonRowParts(j,b),'  ') or '-'
 end
end
-- Tooltip rows whose right side is split into columns (key, time, score) that line up from row
-- to row. The game draws the right text right-aligned in a proportional font, so a "+8" or a
-- narrow "1" shifts everything; each part gets its own right-aligned font string instead, and the
-- real right text keeps the width (invisible) so the tooltip sizes itself as before.
local measure
local function measureWidth(text)
 measure:SetText(text);return measure:GetStringWidth()
end
local function clearColumns(tooltip)
 for _,right in ipairs(tooltip.lkhAligned or {}) do right:SetAlpha(1) end
 for _,cols in pairs(tooltip.lkhCols or {}) do for _,fs in ipairs(cols) do fs:Hide() end end
 tooltip.lkhAligned={}
end
local function alignColumns(tooltip,rows)
 local name=tooltip.GetName and tooltip:GetName()
 if not name or #rows==0 or not _G[name..'TextRight'..rows[1].line] then return end
 if not tooltip.lkhAlignHook then
  tooltip.lkhAlignHook=true;tooltip:HookScript('OnTooltipCleared',clearColumns)
 end
 local font,size,flags=_G[name..'TextRight'..rows[1].line]:GetFont()
 measure=measure or UIParent:CreateFontString(nil,'BACKGROUND');measure:SetFont(font,size,flags)
 local gap=measureWidth('x  x')-measureWidth('xx')
 local widths,widest={},{}
 for _,row in ipairs(rows) do
  for c,part in ipairs(row.parts) do
   local w=measureWidth(part)
   if w>(widths[c] or -1) then widths[c],widest[c]=w,part end
  end
 end
 -- The placeholder is invisible (alpha 0), but icons in a font string ignore its alpha: an icon
 -- column is held open with digits of the same width instead.
 local held={}
 for c,part in ipairs(widest) do held[c]=part:find('|T',1,true) and string.rep('0',math.ceil(widths[c]/math.max(1,measureWidth('0')))) or part end
 local placeholder=table.concat(held,'  ')
 tooltip.lkhCols=tooltip.lkhCols or {};tooltip.lkhAligned=tooltip.lkhAligned or {}
 for _,row in ipairs(rows) do
  local right=_G[name..'TextRight'..row.line]
  right:SetText(placeholder);right:SetAlpha(0);tooltip.lkhAligned[#tooltip.lkhAligned+1]=right
  local cols=tooltip.lkhCols[row.line] or {};tooltip.lkhCols[row.line]=cols
  local x=0
  for c=#row.parts,1,-1 do
   local fs=cols[c]
   if not fs then fs=tooltip:CreateFontString(nil,'ARTWORK');fs:SetJustifyH('RIGHT');cols[c]=fs end
   fs:SetFont(font,size,flags);fs:SetTextColor(1,1,1);fs:ClearAllPoints();fs:SetPoint('RIGHT',right,'RIGHT',-x,0)
   fs:SetText(row.parts[c]);fs:Show()
   x=x+widths[c]+gap
  end
 end
end
-- One line instead of the whole block: for the world tooltip inside instances, where it would
-- cover the timer and the rest of the screen every time the mouse passes over a player.
function H:AddCompactScore(tooltip,name,realm)
 if not name then return end
 local p=self:PlayerScore(name,realm)
 if not p then return end
 local sr,sg,sb=1,.82,0
 if self.settings.scoreColorMode~='custom' then sr,sg,sb=self:ScoreColor(p.score) end
 local rank=self.settings.tipRanks and self:PlayerRank(p)
 tooltip:AddDoubleLine('LKH score',string.format('%.1f',p.score)..(rank and ('  |cffffd100#'..rank..'|r') or ''),.29,.86,.78,sr,sg,sb)
 tooltip:Show()
end
function H:AddScoreTooltip(tooltip,name,realm,selected)
 if not name then return end
 local aligned={}
 local p=self:PlayerScore(name,realm)
 self:PrepareScoreTooltip(p)
 tooltip:AddLine(' ')
 tooltip:AddLine('LKH Mythic+ Score',.29,.86,.78)
 if not p then tooltip:AddLine('Not in the downloaded snapshot.',.7,.7,.7);tooltip:Show();return end
 local sr,sg,sb=1,.82,0
 if self.settings.scoreColorMode~='custom' then sr,sg,sb=self:ScoreColor(p.score) end
 tooltip:AddDoubleLine('Current score',string.format('%.1f',p.score),1,1,1,sr,sg,sb)
 -- Overall rank in the snapshot (players only seen in local runs have none).
 local showRanks=self.settings.tipRanks
 local rank=showRanks and self:PlayerRank(p)
 if rank then tooltip:AddDoubleLine('Current rank','#'..rank,1,1,1,1,.82,0) end
 local currentSpec
 if UnitExists and UnitExists('target') and self:ScoreKey(UnitName('target'),select(2,UnitName('target')))==self:ScoreKey(name,realm) then
  local id=GetInspectSpecialization and GetInspectSpecialization('target')
  if id and id>0 and GetSpecializationInfoByID then currentSpec=select(2,GetSpecializationInfoByID(id)) end
 end
 local ranks={}
 for spec,entry in pairs(showRanks and p.specs or {}) do
  if entry.rank and (not currentSpec or spec==currentSpec) then ranks[#ranks+1]={name=spec,rank=entry.rank} end
 end
 table.sort(ranks,function(a,b) return a.name<b.name end)
 if #ranks>0 then tooltip:AddLine(' ') end
 for _,entry in ipairs(ranks) do
  tooltip:AddDoubleLine('Spec rank',entry.name..' #'..entry.rank,.8,.85,.9,.29,.86,.78)
 end
 if showRanks and p.classRank then
  local tokens={'WARRIOR','PALADIN','HUNTER','ROGUE','PRIEST','DEATHKNIGHT','SHAMAN','MAGE','WARLOCK','MONK','DRUID','DEMONHUNTER'}
  local names={'Warrior','Paladin','Hunter','Rogue','Priest','Death Knight','Shaman','Mage','Warlock','Monk','Druid','Demon Hunter'}
  local c=RAID_CLASS_COLORS and RAID_CLASS_COLORS[tokens[p.class]]
  tooltip:AddDoubleLine('Class rank', (names[p.class] or 'Class')..' #'..p.classRank,.8,.85,.9,c and c.r or 1,c and c.g or 1,c and c.b or 1)
 end
 if #ranks>0 or (showRanks and p.classRank) then tooltip:AddLine(' ') end

 local bestID,best
 for id,b in pairs(p.best) do if not best or b[1]>best[1] then bestID,best=id,b end end
 for _,d in ipairs(self.settings.tipBestRun and (LegionKeyHistoryLeaderboard or {}).dungeons or {}) do
  -- In the group finder (selected = the listed dungeon) the best run turns green when it is in
  -- that dungeon; otherwise "Best for dungeon" adds the player's key there.
  if d.id==bestID then
   if bestID==selected then tooltip:AddDoubleLine('Best run',d.short..' +'..best[2],.3,1,.5,.3,1,.5)
   else tooltip:AddDoubleLine('Best run',d.short..' +'..best[2],.8,.85,.9,1,1,1) end
  end
  if d.id==selected and bestID~=selected then local b=p.best[d.id];tooltip:AddDoubleLine('Best for dungeon',d.short..(b and (' +'..b[2]) or ' --'),.3,1,.5,.3,1,.5) end
 end
 -- Timed keys by level range, like Raider.IO's "Timed +10-14 Runs".
 if self.settings.tipTimedRuns and not p.partial then
  local counts=self:TimedCounts(p)
  tooltip:AddDoubleLine('Timed +10-14 runs',counts.low,.8,.85,.9,1,1,1)
  tooltip:AddDoubleLine('Timed +15-19 runs',counts.high,.8,.85,.9,1,1,1)
  tooltip:AddDoubleLine('Timed +20+ runs',counts.top,.8,.85,.9,1,1,1)
 end
 local dungeons=(LegionKeyHistoryLeaderboard or {}).dungeons or {}
 local function dungeonName(d) return (d.id==selected and '|cff4dff80> ' or '')..d.short..(d.id==selected and '|r' or '') end
 -- Best Fortified / Tyrannical key per dungeon, in place of the best key with its time and score.
 if self.settings.tipWeekSplit and p.weekBest and next(p.weekBest) then
  -- Column heads: the affix icons (the game's own when it has them, else the known textures).
  local function icon(affix,fallback)
   local texture=C_ChallengeMode and C_ChallengeMode.GetAffixInfo and select(3,C_ChallengeMode.GetAffixInfo(affix))
   return '|T'..(texture or fallback)..':14:14:0:0|t'
  end
  local fort,tyr=icon(10,'Interface\\Icons\\ability_toughness'),icon(9,'Interface\\Icons\\achievement_boss_archaedas')
  tooltip:AddLine(' ');tooltip:AddDoubleLine('Best Runs by Dungeon',fort..'  '..tyr,.29,.86,.78,1,1,1)
  aligned[#aligned+1]={line=tooltip:NumLines(),parts={fort,tyr}}
  local ups=self:WeekUpgrades(p)
  for j,d in ipairs(dungeons) do
   local w=p.weekBest[d.id]
   if w then
    -- Stars come from the history run of that level; the file's field has the level only.
    local function level(value,week)
     if not value then return '|cff666666--|r' end
     local run=ups[j] and ups[j][week];local up=run and run.level==math.abs(value) and run.upgrades or 0
     return starKey(math.abs(value),up,value<0)
    end
    tooltip:AddDoubleLine(dungeonName(d),level(w.fort,'fort')..'  '..level(w.tyr,'tyr'),.8,.85,.9,1,1,1)
    aligned[#aligned+1]={line=tooltip:NumLines(),parts={level(w.fort,'fort'),level(w.tyr,'tyr')}}
   end
  end
 elseif self.settings.tipDungeons then
  tooltip:AddLine(' ');tooltip:AddLine('Best Runs by Dungeon',.29,.86,.78)
  for j,d in ipairs(dungeons) do
   local b=p.best[d.id];local late=self:OverTime(j,b);local l=late and .48 or .8
   self:PrepareScoreTooltip(p)
   tooltip:AddDoubleLine(dungeonName(d),p.tooltipRows[d.id],l,late and .48 or .85,late and .48 or .9,1,1,1)
   if b then aligned[#aligned+1]={line=tooltip:NumLines(),parts=self:DungeonRowParts(j,b)} end
  end
 end
 if p.localUpdated then tooltip:AddLine('Includes locally recorded party runs.',.29,.86,.78) end
 if p.partial then tooltip:AddLine('Partial history: player absent from snapshot.',1,.8,.4) end
 alignColumns(tooltip,aligned)
 tooltip:Show()
end
local function scoreLabel(row,name,realm,anchor,x,y)
 if not row.lkhScore then
  row.lkhScore=row:CreateFontString(nil,'OVERLAY','GameFontNormalSmall');row.lkhScore:SetFont(H:FontPath(),11,'')
 end
 row.lkhScore:ClearAllPoints();row.lkhScore:SetPoint('TOPRIGHT',anchor or row,'TOPRIGHT',x or -8,y or -5)
 local p=name and H:PlayerScore(name,realm);H:PrepareScoreTooltip(p);row.lkhPlayerName=name;row.lkhPlayerRealm=realm;row.lkhScore:SetText(name and H:FormatScore(p and p.score) or '')
 row.lkhScore:SetTextColor(H:ScoreColor(p and p.score));row.lkhScore:Show()
end
local function friendName(row)
 if row.buttonType==FRIENDS_BUTTON_TYPE_WOW then local name=GetFriendInfo(row.id);return name end
 if row.buttonType==FRIENDS_BUTTON_TYPE_BNET and BNGetFriendGameAccountInfo then
  for i=1,BNGetNumFriendGameAccounts(row.id) do
   local _,name,client,realm=BNGetFriendGameAccountInfo(row.id,i)
   if client=='WoW' then return name,realm end
  end
 end
end
function H:InstallScoreHooks()
 self.scoreHooks=self.scoreHooks or {}
 -- Blizzard covers the applicant list for group members who are not the leader, which also
 -- blocks the mouse; let the mouse through so everyone can hover applicants.
 local cover=LFGListFrame and LFGListFrame.ApplicationViewer and LFGListFrame.ApplicationViewer.UnempoweredCover
 if cover and not self.scoreHooks.unempoweredCover then
  self.scoreHooks.unempoweredCover=true
  cover:EnableMouse(false);if cover.EnableMouseWheel then cover:EnableMouseWheel(false) end
 end
 -- Player tooltip (mouseover in the world, nameplates, raid frames): keep the game's lines and
 -- add the LKH score below them.
 if GameTooltip and GameTooltip.HookScript and not self.scoreHooks.unitTooltip then
  self.scoreHooks.unitTooltip=true
  GameTooltip:HookScript('OnTooltipSetUnit',function(tooltip)
   if not H.settings.hoverUnit or not H:HoverModifierHeld() then return end
   local _,unit=tooltip:GetUnit()
   if unit and UnitIsPlayer(unit) then
    local name,realm=UnitName(unit)
    if IsInInstance and IsInInstance() then H:AddCompactScore(tooltip,name,realm) else H:AddScoreTooltip(tooltip,name,realm) end
   end
  end)
 end
 local function hook(name,fn) if type(_G[name])=='function' and not self.scoreHooks[name] then hooksecurefunc(name,fn);self.scoreHooks[name]=true end end
 -- Friend tooltip: their key (when their LKH says they're in one), then the score.
 local function friendHover(s)
  if not H.settings.hoverFriends and not H.settings.friendKeyStatus then return end
  local n,r=friendName(s)
  if not n then return end
  if H.AskKeyStatus and (H.settings.friendKeyStatus or H.settings.friendKeyList) then H:AskKeyStatus(n,r) end
  GameTooltip:SetOwner(s,'ANCHOR_RIGHT');GameTooltip:SetText(n)
  if H.AddKeyStatusTooltip then H:AddKeyStatusTooltip(GameTooltip,n) end
  if H.settings.hoverFriends then H:AddScoreTooltip(GameTooltip,n,r) else GameTooltip:Show() end
  if H.WatchKeyStatusTooltip then H:WatchKeyStatusTooltip(s,n,r,friendHover) end
 end
 hook('FriendsFrame_UpdateFriendButton',function(row)
  local name,realm=friendName(row)
  -- "Helmouth Cliffs" -> "Maw of Souls +11" while their LKH says they're in a key.
  local zone=H.settings.friendKeyList and H.KeyStatusZone and name and H:KeyStatusZone(name)
  if zone and row.info then row.info:SetText(zone) end
  if H.settings.scoreFriends then
   scoreLabel(row,name,realm)
   if row.name and name then row.name:SetWidth(math.max(60,row:GetWidth()-110)) end
  elseif row.lkhScore then row.lkhScore:Hide() end
  if not row.lkhHover then
   row.lkhHover=true
   row:HookScript('OnEnter',friendHover)
   row:HookScript('OnLeave',function() GameTooltip:Hide() end)
  end
 end)
 hook('LFGListApplicationViewer_UpdateApplicantMember',function(row,appID,memberIdx)
  local name=C_LFGList.GetApplicantMemberInfo(appID,memberIdx)
  row.lkhPlayerName=name
  local _,activity=C_LFGList.GetActiveEntryInfo();row.lkhActivity=activity
  -- The row's OnEnter is bound to Blizzard's function when the frame is created, so hooking the
  -- global function does nothing; hook the row's own script instead.
  if not row.lkhHover then
   row.lkhHover=true
   row:HookScript('OnEnter',function(s)
    if not H.settings.hoverApplicants or not GameTooltip:IsOwned(s) then return end
    -- Beside the list, like the search results tooltip, instead of over the applicants.
    local applicant=s:GetParent()
    if applicant then GameTooltip:ClearAllPoints();GameTooltip:SetPoint('BOTTOMLEFT',applicant,'TOPRIGHT',28,0) end
    local n=s.lkhPlayerName or C_LFGList.GetApplicantMemberInfo(s:GetParent().applicantID,s.memberIdx)
    H:AddScoreTooltip(GameTooltip,n,nil,H:TooltipDungeon(s.lkhActivity));H:OpaqueTooltip(GameTooltip)
   end)
  end
  H:LayoutApplicantColumns()
  if not H.settings.scoreApplicants then
   if row.lkhScore then row.lkhScore:Hide() end
   -- Blizzard's role icons again: 18px from x=104.
   if row.lkhRoles then
    row.lkhRoles=nil
    for i=1,3 do local icon=row['RoleIcon'..i];if icon then icon:SetSize(18,18) end end
    if row.RoleIcon1 then row.RoleIcon1:ClearAllPoints();row.RoleIcon1:SetPoint('LEFT',104,0) end
   end
   return
  end
  -- Keep the 20px row height and leave role controls/item level in place.
  -- The score sits in its own "IO" column, centred and on the same line as the name.
  -- Role icons shrink to 14px so the Role column gives the name ROLE_TRIM more room; three
  -- icons (tank, healer and damage) still fit.
  row.Name:SetWidth(58+ROLE_TRIM)
  row.lkhRoles=true
  for i=1,3 do local icon=row['RoleIcon'..i];if icon then icon:SetSize(14,14) end end
  if row.RoleIcon1 then row.RoleIcon1:ClearAllPoints();row.RoleIcon1:SetPoint('LEFT',104+ROLE_TRIM,0) end
  scoreLabel(row,name,nil,row,0,-5)
  local font,size,flags=row.Name:GetFont()
  if font then row.lkhScore:SetFont(font,size,flags) end
  row.lkhScore:ClearAllPoints();row.lkhScore:SetPoint('CENTER',row,'LEFT',84+ROLE_TRIM,-1);row.lkhScore:SetJustifyH('CENTER')
  local p=name and H:PlayerScore(name);row.lkhScore:SetText(H:FormatScore(p and p.score,true))
  if row.FriendIcon then row.FriendIcon:ClearAllPoints();row.FriendIcon:SetPoint('RIGHT',row,'LEFT',5,0) end
 end)
 hook('LFGListSearchEntry_Update',function(row)
  if not row.Name or not row.ActivityName then return end
  local info={C_LFGList.GetSearchResultInfo(row.resultID)}
  local activityName=C_LFGList.GetActivityInfo and C_LFGList.GetActivityInfo(info[2])
  local dungeonID=H:TooltipDungeon(info[2]);local dungeon
  for _,d in ipairs((LegionKeyHistoryLeaderboard or {}).dungeons or {}) do if d.id==dungeonID then dungeon=d end end
  -- Blizzard sets the dungeon line to the room the row has for text (less beside voice chat).
  -- Leader's class: from the leaderboard, else the first group member (the leader).
  local p=info[13] and H:PlayerScore(info[13]);local class=p and classes[p.class]
  if not class and C_LFGList.GetSearchResultMemberInfo then class=select(2,C_LFGList.GetSearchResultMemberInfo(row.resultID,1)) end
  H:FormatSearchRow(row.Name,row.ActivityName,info[3],activityName,dungeon and dungeon.short,info[13],row.ActivityName:GetWidth() or 176,info[12],nil,class)
 end)
 hook('LFGListUtil_SetSearchEntryTooltip',function(tooltip,id)
  if not H.settings.hoverSearch then return end
  local name=select(13,C_LFGList.GetSearchResultInfo(id));local _,activity=C_LFGList.GetSearchResultInfo(id);H:AddScoreTooltip(tooltip,name,nil,H:TooltipDungeon(activity));H:OpaqueTooltip(tooltip)
 end)
end
-- True when the player tooltip may show the score: always, or while the chosen key is held.
-- Group finder tooltips sit over the Personal Bests panel, so they get a solid background.
-- Tooltip skins such as ElvUI make tooltips see-through and set that again whenever one opens;
-- the solid background is put back after them and the skin's own value returns afterwards.
local function applyOpaque(tooltip)
 if not tooltip.lkhOpaque then return end
 local r,g,b,a=tooltip:GetBackdropColor()
 if r and a and a<1 then tooltip.lkhSkinAlpha=tooltip.lkhSkinAlpha or a;tooltip:SetBackdropColor(r,g,b,1) end
end
local function restoreOpaque(tooltip)
 tooltip.lkhOpaque=nil
 if tooltip.lkhSkinAlpha then
  local r,g,b=tooltip:GetBackdropColor()
  if r then tooltip:SetBackdropColor(r,g,b,tooltip.lkhSkinAlpha) end
  tooltip.lkhSkinAlpha=nil
 end
end
function H:OpaqueTooltip(tooltip)
 if not tooltip or not tooltip.GetBackdropColor or not tooltip.HookScript then return end
 if not tooltip.lkhOpaqueHooks then
  tooltip.lkhOpaqueHooks=true
  tooltip:HookScript('OnShow',applyOpaque);tooltip:HookScript('OnUpdate',applyOpaque)
  tooltip:HookScript('OnTooltipCleared',restoreOpaque);tooltip:HookScript('OnHide',restoreOpaque)
 end
 tooltip.lkhOpaque=true;applyOpaque(tooltip)
end
-- Applicant list headers: Name | IO | Role | iLvl. The Name header gives up the room for IO.
-- Done when the list updates, after skins such as ElvUI have placed Blizzard's headers.
function H:LayoutApplicantColumns()
 local viewer=LFGListFrame and LFGListFrame.ApplicationViewer
 if not viewer or not viewer.NameColumnHeader or not viewer.RoleColumnHeader then return end
 local name,role=viewer.NameColumnHeader,viewer.RoleColumnHeader
 local show=self.settings.scoreApplicants
 if not viewer.lkhIOHeader then
  if not show then return end
  local io=CreateFrame('Button',nil,viewer,'LFGListColumnHeaderTemplate');viewer.lkhIOHeader=io
  io:SetText('IO');io:SetSize(34,24);io:EnableMouse(false)
  -- ElvUI restyles Blizzard's headers; give this one the same look.
  local E=ElvUI and ElvUI[1];local S=E and E.GetModule and E:GetModule('Skins',true)
  if S and S.HandleButton then pcall(S.HandleButton,S,io,true);if io.Label and io.Label.FontTemplate then pcall(io.Label.FontTemplate,io.Label) end end
  viewer.lkhNameWidth,viewer.lkhRoleWidth=name:GetWidth(),role:GetWidth()
 end
 local io=viewer.lkhIOHeader
 local _,_,_,gap=role:GetPoint(1);gap=tonumber(gap) or 0
 if show then
  name:SetWidth(viewer.lkhNameWidth-34-gap+ROLE_TRIM);role:SetWidth(viewer.lkhRoleWidth-ROLE_TRIM)
  io:ClearAllPoints();io:SetPoint('LEFT',name,'RIGHT',gap,0);io:Show()
  role:ClearAllPoints();role:SetPoint('LEFT',io,'RIGHT',gap,0)
 else
  io:Hide();name:SetWidth(viewer.lkhNameWidth);role:SetWidth(viewer.lkhRoleWidth)
  role:ClearAllPoints();role:SetPoint('LEFT',name,'RIGHT',gap,0)
 end
end
function H:HoverModifierHeld()
 local key=self.settings.hoverModifier
 if key=='ctrl' then return IsControlKeyDown() elseif key=='alt' then return IsAltKeyDown() elseif key=='shift' then return IsShiftKeyDown() end
 return true
end
local socialEvents=CreateFrame('Frame');socialEvents:RegisterEvent('PLAYER_LOGIN');socialEvents:RegisterEvent('ADDON_LOADED');socialEvents:RegisterEvent('PLAYER_ENTERING_WORLD');socialEvents:RegisterEvent('MODIFIER_STATE_CHANGED')
socialEvents:SetScript('OnEvent',function(_,event)
 if event=='MODIFIER_STATE_CHANGED' then
  -- Pressing or releasing the key redraws the tooltip under the mouse, adding or removing the score.
  if H.settings and H.settings.hoverUnit and H.settings.hoverModifier~='always' and GameTooltip:IsShown() then
   local _,unit=GameTooltip:GetUnit()
   if unit then GameTooltip:SetUnit(unit) end
  end
  return
 end
 H:InstallScoreHooks()
 if event=='PLAYER_LOGIN' then H:PlayerScore(UnitName('player'));C_Timer.After(6,function() H:AutoImportSnapshot() end) end
end)
local labels={'Warrior','Paladin','Hunter','Rogue','Priest','Death Knight','Shaman','Mage','Warlock','Monk','Druid','Demon Hunter'}
local realms={'All realms','Evermoon','Tauri','WoD'}
local PAGE=12
local backdrop={bgFile='Interface\\Buttons\\WHITE8X8',edgeFile='Interface\\Buttons\\WHITE8X8',edgeSize=1}
local function text(p,size,x,y,w,value)
 local t=p:CreateFontString(nil,'OVERLAY','GameFontNormal');t:SetFont(H:FontPath(),size,'');t:SetPoint('TOPLEFT',x,y);t:SetWidth(w);t:SetJustifyH('LEFT');t:SetTextColor(.85,.9,.93);t:SetText(value or '')
 -- One line per cell: a value that does not fit is cut with "..." instead of spilling into the next row.
 t:SetWordWrap(false);return t
end
local function button(p,label,w,x,y,fn)
 local b=CreateFrame('Button',nil,p,'UIPanelButtonTemplate');b:SetSize(w,23);b:SetPoint('TOPLEFT',x,y);b:SetText(label);b:SetScript('OnClick',fn);return b
end
-- Matches "name realm" like a plain substring search, without building that string per row.
-- Roles: tank / healer / dps, as the data file names them; the game's own role icons.
local ROLE_NAMES={tank='Tank',healer='Healer',dps='DPS'}
local ROLE_ORDER={'tank','healer','dps'}
local ROLE_COORDS={tank={0,19,22,41},healer={20,39,1,20},dps={20,39,22,41}}
local function roleIcon(role,size)
 local c=ROLE_COORDS[role];if not c then return '' end
 return string.format('|TInterface\\LFGFrame\\UI-LFG-ICON-PORTRAITROLES:%d:%d:0:0:64:64:%d:%d:%d:%d|t',size,size,c[1],c[2],c[3],c[4])
end
-- Tank, healer or dps of a class's spec, from the data file's spec list.
local function specRole(class,spec)
 for _,s in ipairs((LegionKeyHistoryLeaderboard or {}).specs or {}) do
  if s.class==class and s.name==spec then return s.role end
 end
end
-- The game's icon for a class's spec ("Restoration" of druids), looked up once.
local specIcons
local function specIcon(class,spec)
 if not specIcons then
  specIcons={}
  if GetSpecializationInfoForClassID then
   for c=1,12 do for i=1,4 do
    local _,name,_,icon=GetSpecializationInfoForClassID(c,i)
    if name then specIcons[c..':'..name]=icon end
   end end
  end
 end
 return spec and specIcons[class..':'..spec]
end
-- A class name in its class colour ("Paladin" in pink), for the class button and menu.
local function classLabel(id)
 local label=labels[id];if not label then return 'All classes' end
 local c=RAID_CLASS_COLORS and RAID_CLASS_COLORS[classes[id]]
 return c and string.format('|cff%02x%02x%02x%s|r',c.r*255+.5,c.g*255+.5,c.b*255+.5,label) or label
end
-- A spec name with its icon in front, for the spec button and menu.
local function specLabel(class,spec,size)
 local icon=specIcon(class,spec)
 return icon and string.format('|T%s:%d:%d:0:0:64:64:5:59:5:59|t %s',icon,size,size,spec) or spec
end
-- The spec shown beside a player: their highest-scoring one (within a role, when one is picked).
local function mainSpec(p,role)
 local best,score
 for name,s in pairs(p.specs or {}) do
  if (not role or specRole(p.class,name)==role) and (not score or s.score>score) then best,score=name,s.score end
 end
 return best
end
local function searchMatches(name,realm,query)
 if query=='' or name:find(query,1,true) or realm:find(query,1,true) then return true end
 local head,tail=query:match('^(.-) (.*)$')
 return head~=nil and name:sub(-#head)==head and realm:sub(1,#tail)==tail
end
-- Returns leaderboard rows: row numbers, or {row=,score=} entries ranked within one spec or role.
-- Use LeaderboardEntry to get the record to display.
function H:LeaderboardList(query,realm,classID,specName,role)
 local data=LegionKeyHistoryLeaderboard or {};local result={};query=lowerASCII(query or '')
 if not data.names then return result end
 local realmLower={};for i,r in ipairs(data.realmNames) do realmLower[i]=lowerASCII(r) end
 local specPattern=specName and ('#'..specName:gsub('%p','%%%0')..'=([%d.]+):(%d+):')
 local rolePattern=role and (','..role..'=([%d.]+):(%d+)')
 if role then specName=nil;specPattern=nil end
 for row,name in ipairs(data.names) do
  local realmIndex=data.realms[row]
  if (not realm or realm=='All realms' or data.realmNames[realmIndex]==realm) and (not classID or classID==0 or data.classes[row]==classID)
   and searchMatches(name,realmLower[realmIndex],query) then
   if role then
    -- Role scores and ranks: the third field, "dps=1228.3:1,tank=...".
    local score,rank=(','..(data.info[row]:match('^[^|]*|[^|]*|([^|]*)') or '')):match(rolePattern)
    if score then result[#result+1]={row=row,score=tonumber(score),rank=tonumber(rank)} end
   elseif not specName then result[#result+1]=row
   else
    local score,rank=data.info[row]:match(specPattern)
    if score then result[#result+1]={row=row,score=tonumber(score),rank=tonumber(rank)} end
   end
  end
 end
 if specName or role then
  -- The spec (role) rank already orders the same score by time.
  table.sort(result,function(a,b) if a.score~=b.score then return a.score>b.score end;if a.rank~=b.rank then return a.rank<b.rank end;return a.row<b.row end)
  -- Place in this list; the same score and time (the same spec rank) share it: 1, 1, 3.
  for i,e in ipairs(result) do
   local prev=result[i-1]
   e.place=(prev and prev.score==e.score and prev.rank==e.rank) and prev.place or i
  end
 elseif next(self:LocalScores() and self.localRows) then
  -- Locally recorded runs can lift players above their snapshot position.
  table.sort(result,function(a,b) return self:RanksAbove(a,b) end)
 end
 return result
end
function H:LeaderboardEntry(entry,position,specName,role)
 if type(entry)=='number' then return self:LocalScores() and self.localRows[entry] or self:LeaderboardPlayer(entry) end
 if role then
  local p=entry and self:LeaderboardPlayer(entry.row);if not p then return nil end
  -- Best run per dungeon among the role's specs: highest score, then fastest.
  local best={}
  for name,s in pairs(p.specs) do
   if specRole(p.class,name)==role then
    for id,run in pairs(s.best or {}) do
     local old=best[id]
     if not old or run[1]>old[1] or (run[1]==old[1] and run[3]<old[3]) then best[id]=run end
    end
   end
  end
  return {name=p.name,realm=p.realm,class=p.class,score=entry.score,best=best,role=role,iconSpec=mainSpec(p,role),rank=entry.place or position}
 end
 local p=entry and self:LeaderboardPlayer(entry.row);local spec=p and p.specs[specName]
 if not spec then return nil end
 return {name=p.name,realm=p.realm,class=p.class,score=spec.score,best=spec.best,spec=specName,rank=entry.place or position}
end
function H:RefreshLeaderboard()
 local f=self.leaderboardFrame;if not f then return end
 if f.help and f.title then f.help:ClearAllPoints();f.help:SetPoint('LEFT',f.title,'LEFT',math.ceil(f.title:GetStringWidth() or 300)+12,0) end
 local data=LegionKeyHistoryLeaderboard or {};local rows
 local runsView=f.view=='runs'
 f.playersButton:SetEnabled(runsView or f.role and true or false);f.runsButton:SetEnabled(not runsView)
 f.rolesButton:SetEnabled(runsView or not f.role)
 for _,w in ipairs(f.runWidgets or {}) do w:SetShown(runsView) end
 if runsView then
  for _,w in ipairs(f.listOnly or {}) do w:Hide() end
  for _,w in ipairs({f.specButton,f.compareButton,f.compareShow,f.compareView}) do w:Hide() end
  for _,row in ipairs(f.rows) do row:Hide() end
  f.compareHint:SetText('');for _,w in ipairs({f.footer,f.prev,f.pages,f.next}) do w:Show() end
  return self:RefreshRunBoard(f)
 end
 for _,line in ipairs(f.runLines or {}) do line:Hide() end
 f.compareButton:Show()
 f.footer:SetText('Unofficial score: best per dungeon summed. Click a player to see their runs. Hover for details.')
 f.empty:SetText('No matching players. Try All realms or update the snapshot.')
 if f.compareOnly and f.compareCount>0 then
  -- Only the picked players, best score first.
  rows={};for row in pairs(f.compare) do rows[#rows+1]=row end
  table.sort(rows,function(a,b) return self:RanksAbove(a,b) end)
 else
  f.compareOnly=false
  rows=self:LeaderboardList(f.search:GetText(),realms[f.realm],f.classID,f.specName,f.role)
 end
 f.compareButton:SetText(f.compareMode and 'Stop' or 'Compare')
 f.compareShow:SetShown(f.compareMode and not f.compareOnly);f.compareShow:SetText('Show '..f.compareCount)
 f.compareShow:SetEnabled(f.compareCount>=2)
 f.compareHint:SetText(f.compareMode and not f.compareOnly and ('|cfff7b500Comparing: click up to 5 players to pick them ('..f.compareCount..' picked), then click Show '..f.compareCount..'.|r') or '')
 -- The comparison replaces the table: only Stop stays.
 local listing=not f.compareOnly
 for _,w in ipairs(f.listOnly or {}) do w:SetShown(listing) end
 -- Best run per dungeon among the compared players, by run score.
 local bestOf={}
 if f.compareOnly then
  for _,row in ipairs(rows) do
   local p=self:LeaderboardEntry(row)
   for _,d in ipairs(data.dungeons or {}) do local b=p and p.best[d.id];if b and b[1]>(bestOf[d.id] or -1) then bestOf[d.id]=b[1] end end
  end
 end
 local pages=math.max(1,math.ceil(#rows/PAGE));f.page=math.max(1,math.min(f.page,pages))
 f.classButton:SetText(classLabel(f.classID))
 -- Roles view: Tank / Healer / DPS take the place of the class and spec buttons.
 f.classButton:SetShown(listing and not f.role)
 f.specButton:SetShown(f.classID>0 and listing and not f.role);f.specButton:SetText(f.specName and specLabel(f.classID,f.specName,14) or 'All specs')
 for role,b in pairs(f.roleButtons) do b:SetShown(listing and f.role and true or false);b:SetEnabled(f.role~=role) end
 f.status:SetText((data.season or 'No snapshot')..'  |  '..#rows..' players  |  Downloaded '..(data.downloaded or 'never')..self:DownloadedAgo(data.downloaded))
 f.pages:SetText(f.page..' / '..pages);f.prev:SetEnabled(f.page>1);f.next:SetEnabled(f.page<pages)
 f.empty:SetShown(#rows==0 and listing)
 for i,row in ipairs(f.rows) do
  local position=(f.page-1)*PAGE+i;local entry=rows[position];local p=self:LeaderboardEntry(entry,position,f.specName,f.role);row.player=p;row:SetShown(p~=nil and listing)
  row.entryRow=type(entry)=='table' and entry.row or entry
  local picked=f.compareMode and not f.compareOnly and row.entryRow and f.compare[row.entryRow]
  if picked then row:SetBackdropBorderColor(.97,.71,0) else row:SetBackdropBorderColor(.10,.15,.20) end
  if p then
   row.rank:SetText((p.spec or p.role) and p.rank or self:PlayerRank(p) or p.rank);row.name:SetText(p.name);row.realm:SetText(p.realm);row.score:SetText(string.format('%.1f',p.score))
   row.score:SetTextColor(self:ScoreColor(p.score))
   -- Class and spec icons before the name, as on the website.
   local coords=CLASS_ICON_TCOORDS and CLASS_ICON_TCOORDS[classes[p.class]]
   if coords then row.classIcon:SetTexCoord(unpack(coords));row.classIcon:Show() else row.classIcon:Hide() end
   local icon=specIcon(p.class,p.spec or p.iconSpec or mainSpec(p))
   row.specIcon:SetTexture(icon);row.specIcon:SetShown(icon~=nil)
   local c=RAID_CLASS_COLORS and RAID_CLASS_COLORS[classes[p.class]];row.name:SetTextColor(c and c.r or .85,c and c.g or .9,c and c.b or .93)
   for j,d in ipairs(data.dungeons or {}) do
    local best=p.best[d.id]
    row.keys[j]:SetText(best and self:KeyText(best[2],self:KeyUpgrades(best[3],self:DungeonTimer(j)),9) or '|cff657080-|r')
    local top=f.compareOnly and best and best[1]==bestOf[d.id]
    row.keyBg[j]:SetShown(top and true or false)
   end
  end
 end
 self:RefreshCompareView(f,f.compareOnly and rows or nil)
end
-- " (35 min ago)" for the file's "2026-10-07 19:00 UTC" stamp, so the age is clear at a glance.
-- Both times are read as UTC fields through time(), so the local offset cancels out.
function H:DownloadedAgo(stamp)
 local y,mo,d,h,mi=(stamp or ''):match('^(%d+)-(%d+)-(%d+) (%d+):(%d+)')
 if not y then return '' end
 local now=date('!*t');if type(now)~='table' then return '' end;now.isdst=false
 local seconds=time(now)-time({year=tonumber(y),month=tonumber(mo),day=tonumber(d),hour=tonumber(h),min=tonumber(mi),sec=0,isdst=false})
 if seconds<0 then return '' end
 local minutes=math.floor(seconds/60)
 local ago=minutes<1 and 'just now' or minutes<60 and (minutes..' min ago') or minutes<48*60 and (math.floor(minutes/60)..' h ago') or (math.floor(minutes/1440)..' days ago')
 return ' ('..ago..')'
end
-- The comparison: a row per dungeon with each picked player's best run there, the best of them
-- at full brightness and the others dimmed. Two players get a Lead column between them: a bar
-- from the middle towards whoever leads, as long as the lead, with the points beside it.
local SPARE_COLOR={.31,.76,.97}
local VIEW_LEFT,VIEW_RIGHT,LEAD_MID,LEAD_HALF=232,976,562,110
local function put(fs,parent,x,y,w,just) fs:ClearAllPoints();fs:SetPoint('TOPLEFT',parent,'TOPLEFT',x,y);fs:SetWidth(w);fs:SetJustifyH(just);fs:Show() end
function H:RefreshCompareView(f,rows)
 local view=f.compareView;view:SetShown(rows~=nil);if not rows then return end
 local data=LegionKeyHistoryLeaderboard or {};local dungeons=data.dungeons or {}
 local players={};for i,row in ipairs(rows) do players[i]=self:LeaderboardEntry(row) end
 local n=#players;local duel=n==2
 local colors,used={},{}
 for k,p in ipairs(players) do
  local c=RAID_CLASS_COLORS and RAID_CLASS_COLORS[classes[p.class]];local col={c and c.r or .85,c and c.g or .9,c and c.b or .93}
  colors[k]=used[p.class] and SPARE_COLOR or col;used[p.class]=true
 end
 -- Column k: beside the Lead column for two players, evenly spread otherwise.
 local function column(k)
  if duel then return k==1 and VIEW_LEFT or LEAD_MID+LEAD_HALF+20,LEAD_MID-LEAD_HALF-20-VIEW_LEFT,k==1 and 'RIGHT' or 'LEFT' end
  local w=math.floor((VIEW_RIGHT-VIEW_LEFT)/n);return VIEW_LEFT+(k-1)*w,w,'CENTER'
 end
 for k,h in ipairs(view.heads) do
  local p=players[k];h.name:SetShown(p~=nil);h.sub:SetShown(p~=nil)
  if p then
   local x,w,just=column(k)
   put(h.name,view,x+8,-8,w,just);put(h.sub,view,x+8,-26,w,just)
   h.name:SetText(p.name);h.name:SetTextColor(colors[k][1],colors[k][2],colors[k][3])
   h.sub:SetText(self:ColoredScore(p.score)..string.format('  |  #%d',self:PlayerRank(p) or p.rank))
  end
 end
 view.leadHead:SetShown(duel)
 -- Points between the two per dungeon, and the largest, so the bars share one scale.
 local largest=duel and math.abs(players[1].score-players[2].score) or 0
 if duel then
  for _,d in ipairs(dungeons) do
   local x,y=players[1].best[d.id],players[2].best[d.id]
   largest=math.max(largest,math.abs((x and x[1] or 0)-(y and y[1] or 0)))
  end
 end
 largest=math.max(largest,1)
 local function lead(r,diff)
  local points=math.floor(math.abs(diff)*10+.5)/10;local side=diff>=0 and 1 or 2;local c=colors[side]
  r.mid:Show();r.bar:SetShown(points>0)
  if points>0 then
   r.bar:ClearAllPoints();r.bar:SetColorTexture(c[1],c[2],c[3],.85);r.bar:SetSize(math.max(2,LEAD_HALF*points/largest),8)
   r.bar:SetPoint(side==1 and 'RIGHT' or 'LEFT',r,'LEFT',LEAD_MID,0)
  end
  r.value:SetText(points==0 and '=' or string.format('+%.1f',points))
  if points==0 then r.value:SetTextColor(.55,.55,.55) else r.value:SetTextColor(c[1],c[2],c[3]) end
  if side==1 then put(r.value,r,LEAD_MID+6,-9,70,'LEFT') else put(r.value,r,LEAD_MID-76,-9,70,'RIGHT') end
 end
 for i,r in ipairs(view.lines) do
  local d=dungeons[i];local total=i==#dungeons+1;r:SetShown(d~=nil or total)
  if d or total then
   local values={}
   for k,p in ipairs(players) do
    local b=d and p.best[d.id];values[k]=total and p.score or (b and b[1] or 0)
    local x,w,just=column(k);put(r.cells[k],r,x,-8,w,just)
    r.cells[k]:SetText(total and self:ColoredScore(p.score)
     or b and (self:KeyText(b[2],self:KeyUpgrades(b[3],self:DungeonTimer(i)),10)..'   '..self:ColoredScore(b[1],true)) or '|cff657080-|r')
   end
   for k=n+1,#r.cells do r.cells[k]:Hide() end
   local top=math.max(0,unpack(values))
   for k in ipairs(players) do r.cells[k]:SetAlpha((n>1 and values[k]>0 and values[k]<top) and .45 or 1) end
   local map=d and (data.historyMaps or {})[i]
   r.icon:SetShown(map~=nil);if map then r.icon:SetTexture(self:DungeonIcon(map.mapID)) end
   r.name:SetText(total and 'SCORE' or d.name)
   if duel then lead(r,values[1]-values[2]) else r.mid:Hide();r.bar:Hide();r.value:Hide() end
  end
 end
end
function H:OpenLeaderboard()
 if not self.leaderboardFrame then self:CreateLeaderboard() end
 for _,f in pairs({self.frame,self.statsFrame,self.daysFrame}) do f:Hide() end
 self.leaderboardFrame:Show();self:RefreshLeaderboard();self:Front(self.leaderboardFrame)
end
function H:CreateLeaderboard()
 local data=LegionKeyHistoryLeaderboard or {};local f=CreateFrame('Frame','LegionKeyHistoryLeaderboardFrame',UIParent);self.leaderboardFrame=f
 f:SetSize(1040,560);f:SetPoint('CENTER');f:SetScale(self.frame and self.frame:GetScale() or 1);f:SetClampedToScreen(true)
 f:SetBackdrop(backdrop);f:SetBackdropColor(.025,.035,.05,1);f:SetBackdropBorderColor(.17,.30,.34);f:EnableMouse(true)
 f:SetMovable(true);f:RegisterForDrag('LeftButton');f:SetScript('OnDragStart',f.StartMoving);f:SetScript('OnDragStop',f.StopMovingOrSizing)
 table.insert(UISpecialFrames,'LegionKeyHistoryLeaderboardFrame')
 f:HookScript('OnHide',function() H:DropRunCaches() end)
 f.title=text(f,23,22,-18,650,'|cff4adbc8MYTHIC+|r  Player leaderboard')
 button(f,'Your runs',95,875,-20,function() f:Hide();H:OpenJournal() end)
 button(f,'X',24,994,-20,function() f:Hide() end)
 f.status=text(f,11,24,-51,980)
 f.search=CreateFrame('EditBox',nil,f,'InputBoxTemplate');f.search:SetSize(270,22);f.search:SetPoint('TOPLEFT',29,-87);f.search:SetAutoFocus(false)
 f.search:SetScript('OnEscapePressed',function(s) s:ClearFocus() end)
 f.searchLabel=text(f,10,24,-72,280,'SEARCH PLAYER / REALM')
 -- Always every realm (Evermoon, Tauri and WoD share one leaderboard in the game).
 f.realm=1;f.classID=0;f.page=1;f.dungeon=false;f.role=false
 -- A drop-down with every class in its colour, like the spec button.
 f.classButton=button(f,'All classes',125,321,-86,function()
  if not f.classMenu then f.classMenu=CreateFrame('Frame','LKHClassMenu',UIParent,'UIDropDownMenuTemplate') end
  local function selectClass(id) f.classID=id;f.specName=false;f.role=false;f.page=1;H:RefreshLeaderboard() end
  local menu={{text='All classes',checked=f.classID==0,func=function() selectClass(0) end}}
  for id in ipairs(labels) do
   menu[#menu+1]={text=classLabel(id),checked=f.classID==id,func=function() selectClass(id) end}
  end
  H:Menu(menu,f.classMenu)
 end)
 f.specButton=button(f,'All specs',125,458,-86,function()
  if not f.specMenu then f.specMenu=CreateFrame('Frame','LKHSpecMenu',UIParent,'UIDropDownMenuTemplate') end
  local function selectSpec(name) f.specName=name;f.page=1;H:RefreshLeaderboard() end
  local menu={{text='All specs',checked=not f.specName,func=function() selectSpec(nil) end}}
  for _,spec in ipairs((LegionKeyHistoryLeaderboard or {}).specs or {}) do
   if spec.class==f.classID then local name=spec.name;menu[#menu+1]={text=specLabel(spec.class,name,16),checked=f.specName==name,func=function() selectSpec(name) end} end
  end
  H:Menu(menu,f.specMenu)
 end)
 f.findButton=button(f,'Find me',75,732,-86,function() f.classID=0;f.specName=nil;f.role=false;f.page=1;f.search:SetText(UnitName('player') or '');H:RefreshLeaderboard() end)
 f.clearButton=button(f,'Clear',65,817,-86,function() f.classID=0;f.specName=nil;f.role=false;f.page=1;f.search:SetText('');H:RefreshLeaderboard() end)
 -- Roles: the tank, healer or DPS ladder, each player scored on the runs they played in it.
 -- Roles view: which ladder, each player scored on the runs they played in that role.
 f.roleButtons={}
 for i,role in ipairs(ROLE_ORDER) do
  f.roleButtons[role]=button(f,roleIcon(role,16)..' '..ROLE_NAMES[role],100,321+(i-1)*105,-86,function() f.role=role;f.page=1;H:RefreshLeaderboard() end)
 end
 -- "i" next to the title: how the score works and where the data comes from.
 local help=CreateFrame('Button',nil,f);help:SetSize(22,22);help:SetPoint('TOPLEFT',335,-22);f.help=help
 help:SetBackdrop(backdrop);help:SetBackdropColor(.06,.08,.105,1);help:SetBackdropBorderColor(.29,.86,.78)
 help.label=text(help,13,0,-4,22,'i');help.label:SetJustifyH('CENTER');help.label:SetTextColor(.29,.86,.78)
 help:SetScript('OnEnter',function(s)
  GameTooltip:SetOwner(s,'ANCHOR_LEFT');GameTooltip:SetText('Raider.IO-style score (unofficial)')
  GameTooltip:AddLine('Each dungeon adds half its best Fortified key and half its best Tyrannical key (like Tauri Achievements).',1,1,1,true)
  GameTooltip:AddLine('Timed: 50 + 7.5 x level + 12.5 x fraction under timer.',.8,.9,.9,true)
  GameTooltip:AddLine('Overtime: 50 + 7.5 x (level - 1) - 20 x fraction over timer. More than 40% over the timer scores 0.',.8,.9,.9,true)
  -- update_leaderboard_api.py reads the Tauri API live; update_leaderboard.py the GitHub snapshot.
  local live=(data.source or ''):find('Tauri armory API',1,true)
  GameTooltip:AddLine('Scored with the Tauri Achievements formula; these are not official Raider.IO ratings.',1,.8,.3,true)
  GameTooltip:AddLine('Keys you recorded yourself count straight away for everyone in them; all other runs arrive with the next file update.',1,1,1,true)
  if live then
   GameTooltip:AddLine('Read from the Tauri API outside WoW. Newer runs arrive with the next leaderboard file; /reload to load it.',1,1,1,true)
   GameTooltip:AddLine('Source: Tauri armory API (chapi.tauri.hu)',.6,.8,.8,true)
   GameTooltip:AddLine('Read from the API: '..(data.downloaded or '?'),.6,.8,.8,true)
  else
   GameTooltip:AddLine('Run Update Leaderboard.cmd outside WoW, then /reload. Requires Python 3.',1,1,1,true)
   GameTooltip:AddLine('Source: tauriachievements/tauriachievements.github.io',.6,.8,.8,true)
   GameTooltip:AddLine('Source commit: '..(data.revision or '?'):sub(1,12)..' ('..(data.sourceDate or '?')..')',.6,.8,.8,true)
  end
  GameTooltip:Show()
 end);help:SetScript('OnLeave',function() GameTooltip:Hide() end)
 -- Compare: pick players (click their rows), then Show to see only them, with the best
 -- run in each dungeon highlighted.
 -- Runs view: dungeon tiles as on the journal, smaller: All (default) or one dungeon.
 f.dungeonTiles={}
 for j=0,#(data.dungeons or {}) do
  local d=(data.dungeons or {})[j];local map=(data.historyMaps or {})[j]
  local b=CreateFrame('Button',nil,f);b:SetSize(46,46);b:SetPoint('TOPLEFT',24+j*50,-82);b.slot=d and j or 0
  b:SetBackdrop(backdrop);b:SetBackdropColor(.06,.085,.11,1);b:SetBackdropBorderColor(.16,.20,.25)
  local icon=b:CreateTexture(nil,'ARTWORK');icon:SetSize(28,28);icon:SetPoint('TOP',0,-3);icon:SetTexCoord(.07,.93,.07,.93)
  icon:SetTexture(map and map.mapID and H:DungeonIcon(map.mapID) or 'Interface\\Icons\\INV_Misc_Map_01')
  local label=text(b,8,0,-33,46,d and d.short or 'ALL');label:SetJustifyH('CENTER')
  b:SetHighlightTexture('Interface\\Buttons\\ButtonHilight-Square','ADD')
  b:SetScript('OnClick',function(s) f.dungeon=s.slot>0 and s.slot or false;f.page=1;H:RefreshLeaderboard() end)
  b:SetScript('OnEnter',function(s) GameTooltip:SetOwner(s,'ANCHOR_TOP');GameTooltip:SetText(d and d.name or 'All dungeons')
   GameTooltip:AddLine(d and 'Runs in this dungeon only' or 'Runs in every dungeon',.6,.8,.8);GameTooltip:Show() end)
  b:SetScript('OnLeave',function() GameTooltip:Hide() end)
  f.dungeonTiles[#f.dungeonTiles+1]=b
 end
 -- Players or Runs. The Runs view ranks every run in the file by its score, as on the website.
 f.view='players';f.runOrder='best'
 f.playersButton=button(f,'Players',80,605,-20,function() f.view='players';f.role=false;f.page=1;H:RefreshLeaderboard() end)
 f.runsButton=button(f,'Runs',80,690,-20,function() f.view='runs';f.role=false;f.page=1;H:RefreshLeaderboard() end)
 f.rolesButton=button(f,'Roles',80,775,-20,function()
  f.view='players';f.role=f.role or 'tank';f.classID=0;f.specName=false;f.page=1;H:RefreshLeaderboard()
 end)
 f.runOrderButton=button(f,'Order: Best',115,895,-94,function() f.runOrder=f.runOrder=='best' and 'latest' or 'best';f.page=1;H:RefreshLeaderboard() end)
 f.runHeaders,f.runLines=H:CreateRunLines(f,-140,-158)
 f.runWidgets={f.runOrderButton}
 for _,w in ipairs(f.runHeaders) do f.runWidgets[#f.runWidgets+1]=w end
 for _,b in ipairs(f.dungeonTiles) do f.runWidgets[#f.runWidgets+1]=b end
 f.compare={};f.compareCount=0;f.compareMode=false;f.compareOnly=false
 f.compareButton=button(f,'Compare',70,895,-86,function()
  f.compareMode=not f.compareMode
  if not f.compareMode then f.compare={};f.compareCount=0;f.compareOnly=false end
  f.page=1;H:RefreshLeaderboard()
 end)
 f.compareShow=button(f,'Show',60,970,-86,function() f.compareOnly=not f.compareOnly;f.page=1;H:RefreshLeaderboard() end)
 f.compareHint=text(f,11,24,-112,980,'')
 f.tableHeaders={text(f,10,24,-126,45,'RANK'),text(f,10,79,-126,205,'PLAYER'),text(f,10,290,-126,105,'REALM')};f.scoreHeader=text(f,10,402,-126,75,'SCORE')
 f.dungeonHeaders={}
 for j,d in ipairs(data.dungeons or {}) do f.dungeonHeaders[j]=text(f,10,486+(j-1)*59,-126,56,d.short) end
 f.rows={}
 for i=1,PAGE do
  local row=CreateFrame('Button',nil,f);f.rows[i]=row;row:SetSize(992,28);row:SetPoint('TOPLEFT',24,-145-(i-1)*30)
  row:SetBackdrop(backdrop);row:SetBackdropColor(.06,.08,.105,1);row:SetBackdropBorderColor(.10,.15,.20)
  row:SetHighlightTexture('Interface\\Buttons\\ButtonHilight-Square','ADD')
  row.rank=text(row,11,4,-7,46);row.name=text(row,12,93,-7,167);row.realm=text(row,11,266,-7,105);row.score=text(row,12,378,-7,75);row.keys={};row.keyBg={};row.keyCells={}
  row.classIcon=row:CreateTexture(nil,'ARTWORK');row.classIcon:SetSize(16,16);row.classIcon:SetPoint('TOPLEFT',55,-6)
  row.classIcon:SetTexture('Interface\\TargetingFrame\\UI-Classes-Circles')
  row.specIcon=row:CreateTexture(nil,'ARTWORK');row.specIcon:SetSize(16,16);row.specIcon:SetPoint('TOPLEFT',73,-6)
  for j=1,#(data.dungeons or {}) do
   -- Each key is its own hover target: that run's time, result and score.
   local cell=CreateFrame('Button',nil,row);cell:SetSize(57,28);cell:SetPoint('TOPLEFT',456+(j-1)*59,0)
   -- Compare highlight: on the cell itself, so the row background cannot cover it.
   row.keyBg[j]=cell:CreateTexture(nil,'BACKGROUND');row.keyBg[j]:SetPoint('TOPLEFT',1,-3);row.keyBg[j]:SetPoint('BOTTOMRIGHT',-3,3)
   row.keyBg[j]:SetColorTexture(.97,.71,0,.35);row.keyBg[j]:Hide()
   cell:SetHighlightTexture('Interface\\Buttons\\ButtonHilight-Square','ADD')
   row.keys[j]=text(cell,11,6,-7,52);row.keyCells[j]=cell
   cell:SetScript('OnEnter',function(s)
    local p=row.player;local d=(LegionKeyHistoryLeaderboard.dungeons or {})[j];if not p or not d then return end
    local b=p.best[d.id];GameTooltip:SetOwner(s,'ANCHOR_TOP')
    if not b then GameTooltip:SetText(d.name..': no run');GameTooltip:Show();return end
    local up=H:KeyUpgrades(b[3],H:DungeonTimer(j))
    GameTooltip:SetText(d.name..'  '..H:KeyText(b[2],up))
    GameTooltip:AddLine(H:Clock(b[3])..'  '..(up>0 and ('timed +'..up) or 'over time'),1,1,1)
    GameTooltip:AddDoubleLine('Run score',string.format('%.1f',b[1]),.8,.85,.9,1,.82,0)
    if b[4] and b[4]>0 then GameTooltip:AddLine(date('%a %d %b %Y  %H:%M',b[4]),.6,.65,.7) end
    GameTooltip:Show()
   end)
   cell:SetScript('OnLeave',function() GameTooltip:Hide() end)
   cell:SetScript('OnClick',function() local click=row:GetScript('OnClick');if click then click(row) end end)
  end
  -- Click: open that player's runs, or pick them while comparing.
  row:SetScript('OnClick',function(s)
   local p=s.player;if not p or not s.entryRow then return end
   if f.compareMode then
    if f.compare[s.entryRow] then f.compare[s.entryRow]=nil;f.compareCount=f.compareCount-1
    elseif f.compareCount<5 then f.compare[s.entryRow]=true;f.compareCount=f.compareCount+1 end
    H:RefreshLeaderboard()
   else
    H:OpenPlayerRuns(s.entryRow)
   end
  end)
  row:SetScript('OnEnter',function(s)
   local p=s.player;if not p then return end
   GameTooltip:SetOwner(s,'ANCHOR_LEFT');GameTooltip:SetText(p.name..' - '..p.realm)
   GameTooltip:AddLine(string.format('%.1f points | Rank %d',p.score,p.spec and p.rank or H:PlayerRank(p) or p.rank),1,.82,0)
   if p.spec then GameTooltip:AddLine(p.spec..' runs only',.29,.86,.78) end
   for j,d in ipairs(data.dungeons or {}) do local b=p.best[d.id];local late=H:OverTime(j,b)
    GameTooltip:AddDoubleLine(grey(d.name,late),b and grey(string.format('+%d  %s  |  %.1f',b[2],H:Clock(b[3]),b[1]),late) or '-',.85,.9,.93,1,1,1)
   end
   GameTooltip:Show()
  end);row:SetScript('OnLeave',function() GameTooltip:Hide() end)
 end
 -- The comparison (RefreshCompareView), in place of the table while comparing.
 local view=CreateFrame('Frame',nil,f);f.compareView=view;view:SetSize(992,350);view:SetPoint('TOPLEFT',24,-114)
 view:SetBackdrop(backdrop);view:SetBackdropColor(.035,.05,.07,1);view:SetBackdropBorderColor(.10,.15,.20)
 text(view,10,12,-16,200,'DUNGEON')
 view.heads={}
 for k=1,5 do
  local h={name=text(view,13,0,-8,180,''),sub=text(view,10,0,-26,180,'')};h.sub:SetTextColor(.6,.65,.7);view.heads[k]=h
 end
 view.leadHead=text(view,10,LEAD_MID-52,-16,120,'LEAD');view.leadHead:SetJustifyH('CENTER');view.leadHead:SetTextColor(.97,.71,0)
 view.lines={}
 for i=1,#(data.dungeons or {})+1 do
  local r=CreateFrame('Frame',nil,view);r:SetSize(976,28);r:SetPoint('TOPLEFT',8,-46-(i-1)*29)
  local bg=r:CreateTexture(nil,'BACKGROUND');bg:SetAllPoints();bg:SetColorTexture(1,1,1,i%2==1 and .03 or 0)
  r.icon=r:CreateTexture(nil,'ARTWORK');r.icon:SetSize(22,22);r.icon:SetPoint('LEFT',4,0);r.icon:SetTexCoord(.07,.93,.07,.93)
  r.name=text(r,11,32,-8,190,'')
  r.cells={};for k=1,5 do r.cells[k]=text(r,11,0,-8,180,'') end
  r.mid=r:CreateTexture(nil,'ARTWORK');r.mid:SetColorTexture(.35,.4,.45,1);r.mid:SetSize(1,18);r.mid:SetPoint('CENTER',r,'LEFT',LEAD_MID,0)
  r.bar=r:CreateTexture(nil,'ARTWORK');r.value=text(r,10,0,-9,70,'')
  view.lines[i]=r
 end
 view:Hide()
 f.empty=text(f,14,25,-200,980,'No matching players. Try All realms or update the snapshot.');f.empty:SetJustifyH('CENTER')
 f.footer=text(f,10,24,-521,780,'Unofficial score: best per dungeon summed. Click a player to see their runs. Hover for details.')
 f.prev=button(f,'<',30,880,-515,function() f.page=f.page-1;H:RefreshLeaderboard() end)
 f.pages=text(f,11,920,-521,65)
 f.next=button(f,'>',30,986,-515,function() f.page=f.page+1;H:RefreshLeaderboard() end)
 f.search:SetScript('OnTextChanged',function() f.page=1;H:RefreshLeaderboard() end)
 f.listOnly={f.search,f.searchLabel,f.classButton,f.findButton,f.clearButton,f.footer,f.prev,f.pages,f.next,f.scoreHeader}
 for _,b in pairs(f.roleButtons) do f.listOnly[#f.listOnly+1]=b end
 for _,w in ipairs(f.tableHeaders) do f.listOnly[#f.listOnly+1]=w end
 for _,w in ipairs(f.dungeonHeaders) do f.listOnly[#f.listOnly+1]=w end
 f:Hide()
end

-- A player's runs -------------------------------------------------------------------------------

-- Keystone upgrades for a clear: 3 within 60% of the timer, 2 within 80%, 1 in time, 0 over.
function H:KeyUpgrades(seconds,timer)
 if not timer or not seconds or seconds>timer then return 0 end
 return seconds<=timer*.6 and 3 or seconds<=timer*.8 and 2 or 1
end
-- Leaderboard keys use the shared style: stars when timed, faded when over time.
function H:KeyText(level,upgrades,size)
 return self:KeyStars(level,upgrades,upgrades==0,size)
end
-- Timer of the j-th dungeon in the leaderboard file (historyMaps follows the dungeon order).
function H:DungeonTimer(j)
 local maps=(LegionKeyHistoryLeaderboard or {}).historyMaps
 return maps and maps[j] and maps[j].timer
end

local function runScore(level,seconds,timer)
 if not timer or timer<=0 or seconds<=0 then return 0 end
 local ratio=seconds/timer
 local score=ratio<=1 and (50+7.5*level+12.5*(1-ratio)) or (50+7.5*(level-1)-20*(ratio-1))
 return math.floor(math.max(0,score)*10+.5)/10
end
-- One line of the file's run history: map|level|ms|stamp|[score|]affixes|party.
local function historyFields(line)
 local map,level,ms,stamp,aff,party=line:match('^(%d+)|(%d+)|(%d+)|(%d+)|([^|]*)|([^|]*)$')
 if not map then map,level,ms,stamp,aff,party=line:match('^(%d+)|(%d+)|(%d+)|(%d+)|[%d.]+|([^|]*)|([^|]*)$') end
 return map,level,ms,stamp,aff,party
end
-- A run, ready to show, from one history line.
local function historyRun(data,line)
 local map,level,ms,stamp,aff,party=historyFields(line);if not map then return nil end
 local slot=tonumber(map);local info=data.historyMaps[slot] or {}
 local seconds=tonumber(ms)/1000;local timer=info.timer
 local dungeon=data.dungeons and data.dungeons[slot] or {}
 local run={line=line,slot=slot,mapID=info.mapID,dungeon={name=info.name or dungeon.name,short=dungeon.short},level=tonumber(level),seconds=seconds,stamp=tonumber(stamp),
  affixes={},members={},score=runScore(tonumber(level),seconds,timer),upgrades=H:KeyUpgrades(seconds,timer)}
 for a in aff:gmatch('%d+') do run.affixes[#run.affixes+1]=tonumber(a) end
 for r,s in party:gmatch('(%d+):?(%d*)') do run.members[#run.members+1]={row=tonumber(r),spec=data.specs and data.specs[tonumber(s) or 0]} end
 return run
end
-- 'fort' or 'tyr' for a history run. Keys below +10 lack that affix and take it from their week:
-- the weeks are the stretches in which +10 runs share one affix set (learnt once per file). A
-- run between two weeks goes to the earlier one when its affixes start that week's set, else to
-- the next one, like the file's own Fortified / Tyrannical field.
local function weekType(data,stamp,aff)
 local function typeOf(set) return set:find('%f[%d]10%f[%D]') and 'fort' or set:find('%f[%d]9%f[%D]') and 'tyr' or nil end
 if aff:match('^%d+,%d+,%d+$') then return typeOf(aff) end
 local weeks=data.weekSegments
 if not weeks then
  -- Only the +10 runs (three affixes) are copied out of the text.
  local full={};local s,init=data.historyText,1
  while init<=#s do
   local stamp,set=s:match('^%d+|%d+|%d+|(%d+)|(%d+,%d+,%d+)|',init)
   if not stamp then stamp,set=s:match('^%d+|%d+|%d+|(%d+)|[%d.]+|(%d+,%d+,%d+)|',init) end
   if stamp then full[#full+1]={tonumber(stamp),set} end
   init=(s:find('\n',init,true) or #s)+1
  end
  table.sort(full,function(a,b) return a[1]<b[1] end)
  weeks={}
  for _,r in ipairs(full) do
   local last=weeks[#weeks]
   if last and last.set==r[2] then last.last=r[1] else weeks[#weeks+1]={set=r[2],first=r[1],last=r[1]} end
  end
  data.weekSegments=weeks
 end
 for i,w in ipairs(weeks) do
  if stamp<=w.last then
   local before=weeks[i-1]
   if stamp<w.first and before and aff~='' and before.set:sub(1,#aff+1)==aff..',' and w.set:sub(1,#aff+1)~=aff..',' then return typeOf(before.set) end
   return typeOf(w.set)
  end
 end
 return weeks[#weeks] and typeOf(weeks[#weeks].set)
end
-- Calls fn(map,level,ms,stamp,aff,lineStart) for each history run a leaderboard row was in.
local function eachRowRun(row,fn)
 local data=LegionKeyHistoryLeaderboard;local s=data and data.historyText
 if not s or not row then return end
 eachRowLine(s,row,function(start)
  local map,level,ms,stamp,aff=fieldsAt(s,start)
  if map then fn(tonumber(map),tonumber(level),tonumber(ms),tonumber(stamp),aff,start) end
 end)
end
-- One pass over a player's (PlayerScore record) runs for both tooltip sections:
-- weekUpgrades, the chests of their best Fortified and Tyrannical run per dungeon slot
-- ([slot]={fort=run,tyr=run}, run={level,upgrades}; the file's Fortified / Tyrannical field holds
-- only the key level), and timedCounts, the keys timed at +10 to +14, +15 to +19 and +20 and above.
local function playerRunStats(p)
 if p.weekUpgrades then return end
 local weeks,counts={},{low=0,high=0,top=0};p.weekUpgrades,p.timedCounts=weeks,counts
 if p.partial then return end
 local data=LegionKeyHistoryLeaderboard
 if p.packedStats then
  -- "low,high,top;ups": ups has two digits per dungeon slot, the chests of the best Fortified
  -- and Tyrannical run (the ones in weekBest); missing digits are 0.
  local low,high,top,ups=p.packedStats:match('^(%d+),(%d+),(%d+);(%d*)$')
  counts.low,counts.high,counts.top=tonumber(low) or 0,tonumber(high) or 0,tonumber(top) or 0
  ups=ups or ''
  for j,d in ipairs(data.dungeons or {}) do
   local w=p.weekBest and p.weekBest[d.id]
   if w then
    local function run(value,digit) return value and {level=math.abs(value),upgrades=tonumber(ups:sub(digit,digit)) or 0} or nil end
    weeks[j]={fort=run(w.fort,2*j-1),tyr=run(w.tyr,2*j)}
   end
  end
  return
 end
 eachRowRun(p.row or p.rank,function(slot,level,ms,stamp,aff)
  local timer=(data.historyMaps[slot] or {}).timer
  if level>=10 and timer and ms<=timer*1000 then
   local range=level>=20 and 'top' or level>=15 and 'high' or 'low'
   counts[range]=counts[range]+1
  end
  local week=weekType(data,stamp,aff)
  if not week then return end
  local seconds=ms/1000;local score=runScore(level,seconds,timer)
  local runs=weeks[slot] or {};weeks[slot]=runs;local old=runs[week]
  if not old or score>old.score or (score==old.score and seconds<old.seconds) then
   runs[week]={score=score,seconds=seconds,level=level,upgrades=H:KeyUpgrades(seconds,timer)}
  end
 end)
end
function H:WeekUpgrades(p) playerRunStats(p);return p.weekUpgrades end
function H:TimedCounts(p) playerRunStats(p);return p.timedCounts end
-- Every history run, numbered in file order: where its line starts and its dungeon slot. Flat
-- number lists, once per file (a table per run took over 20 MB). Files sorted by run score
-- (historyOrder "score") need nothing more for the ranking: run n is rank n.
function H:RunIndex()
 local data=LegionKeyHistoryLeaderboard;if not data or not data.historyText then return nil end
 if data.runIndex then return data.runIndex end
 local s=data.historyText;local starts,slots={},{}
 local init,n=1,0
 while init<=#s do
  -- The map field is a short number; Lua keeps one copy of each, so this allocates nothing per run.
  local map,after=s:match('^(%d+)|()',init)
  if map then n=n+1;starts[n],slots[n]=init,tonumber(map) end
  init=(s:find('\n',after or init,true) or #s)+1
 end
 data.runIndex={starts=starts,slots=slots,count=n}
 return data.runIndex
end
-- Run end times (and run scores, with scores=true) by run number, added to the index once.
local function indexTimes(idx,scores)
 if idx.stamps and (idx.scores or not scores) then return end
 local data=LegionKeyHistoryLeaderboard;local s=data.historyText
 local stamps,values={},scores and {} or nil
 for n=1,idx.count do
  if values then
   local level,ms,stamp=s:match('^%d+|(%d+)|(%d+)|(%d+)|',idx.starts[n])
   stamps[n]=tonumber(stamp);values[n]=runScore(tonumber(level),tonumber(ms)/1000,(data.historyMaps[idx.slots[n]] or {}).timer)
  else stamps[n]=tonumber(s:match('^%d+|%d+|%d+|(%d+)|',idx.starts[n])) end
 end
 idx.stamps=stamps;if values then idx.scores=values end
end
-- The history line of run number n.
function H:RunLine(n)
 local data=LegionKeyHistoryLeaderboard;local idx=self:RunIndex();local start=idx and idx.starts[n]
 if not start then return nil end
 local s=data.historyText;return s:sub(start,(s:find('\n',start,true) or #s+1)-1)
end
-- Run numbers ranked by run score (best first; the earlier run wins a tie), for all dungeons
-- (slot nil) or one; list.rank[n] is run n's place. Kept once per file.
function H:RunRanking(slot)
 local data=LegionKeyHistoryLeaderboard;local idx=self:RunIndex();if not idx then return {rank={}} end
 local cache=data.runRanking;if not cache then cache={};data.runRanking=cache end
 local key=slot or 0;if cache[key] then return cache[key] end
 local list,slots={},idx.slots
 for n=1,idx.count do if not slot or slots[n]==slot then list[#list+1]=n end end
 if data.historyOrder~='score' then
  indexTimes(idx,true)
  local scores,stamps=idx.scores,idx.stamps
  table.sort(list,function(a,b)
   if scores[a]~=scores[b] then return scores[a]>scores[b] end
   if stamps[a]~=stamps[b] then return stamps[a]<stamps[b] end
   return a<b
  end)
 end
 -- Every run in a sorted file: run n is rank n, no table needed.
 local rank
 if not slot and data.historyOrder=='score' then rank=setmetatable({},{__index=function(_,n) return n end})
 else rank={};for i,n in ipairs(list) do rank[n]=i end end
 list.rank=rank
 cache[key]=list
 return list
end
-- Once the leaderboard and player-runs windows are both closed, the run lists go (6-7 MB); they
-- are built again the next time one opens.
function H:DropRunCaches()
 local data=LegionKeyHistoryLeaderboard
 if not data or (self.leaderboardFrame and self.leaderboardFrame:IsShown()) or (self.playerRunsFrame and self.playerRunsFrame:IsShown()) then return end
 data.runIndex,data.runRanking=nil,nil
end
-- The same runs newest first; each keeps its score rank.
function H:LatestRuns(slot)
 local data=LegionKeyHistoryLeaderboard or {};local key='latest'..(slot or 0)
 local cache=data.runRanking or {};if cache[key] then return cache[key] end
 local ranked=self:RunRanking(slot);local idx=self:RunIndex()
 local list={rank=ranked.rank};for i,n in ipairs(ranked) do list[i]=n end
 if not idx then return list end
 indexTimes(idx)
 local stamps,rank=idx.stamps,ranked.rank
 table.sort(list,function(a,b) if stamps[a]~=stamps[b] then return stamps[a]>stamps[b] end;return rank[a]<rank[b] end)
 data.runRanking[key]=list;return list
end
-- Every run in the leaderboard file that a character (leaderboard row) played; run.n is its run number.
function H:PlayerRuns(row)
 local data=LegionKeyHistoryLeaderboard
 if not row or not data or not data.historyText then return {} end
 local runs,s={},data.historyText
 local idx=self:RunIndex();local starts=idx.starts
 eachRowLine(s,row,function(start)
  local run=historyRun(data,s:sub(start,(s:find('\n',start,true) or #s+1)-1))
  if run then
   local lo,hi=1,idx.count
   while lo<=hi do local mid=math.floor((lo+hi)/2);local v=starts[mid];if v==start then run.n=mid;break elseif v<start then lo=mid+1 else hi=mid-1 end end
   runs[#runs+1]=run
  end
 end)
 return runs
end
-- "12 min ago", "5 h ago", "3 d ago".
function H:Ago(stamp)
 local minutes=math.max(0,math.floor((time()-stamp)/60))
 if minutes<1 then return 'just now' elseif minutes<60 then return minutes..' min ago' end
 local hours=math.floor(minutes/60)
 return hours<24 and (hours..' h ago') or (math.floor(hours/24)..' d ago')
end
local function memberText(data,member)
 local key=data.names[member.row];if not key then return '?' end
 local display=data.info[member.row]:match('^([^|]*)|')
 local name=display~='' and display or key:gsub('^[a-z]',string.upper)
 local c=RAID_CLASS_COLORS and RAID_CLASS_COLORS[classes[data.classes[member.row]]]
 return c and string.format('|cff%02x%02x%02x%s|r',c.r*255,c.g*255,c.b*255,name) or name
end
-- Run lists (the leaderboard's Runs view and a player's runs): name, x, width. The dungeon's
-- icon sits left of its name.
local RUN_COLUMNS={{'RANK',8,40},{'DUNGEON',50,64},{'LEVEL',122,78},{'TIME',204,56},{'AFFIXES',264,68},{'TANK',336,116},{'HEALER',454,116},{'DPS',572,276},{'SCORE',852,56},{'COMPLETED',912,76}}
local RUN_ICON_X=50
function H:CreateRunLines(f,headerY,firstY)
 local headers={}
 for k,col in ipairs(RUN_COLUMNS) do headers[k]=text(f,10,24+col[2],headerY,col[3],col[1]) end
 local lines={}
 for i=1,PAGE do
  local line=CreateFrame('Button',nil,f);lines[i]=line;line:SetSize(992,28);line:SetPoint('TOPLEFT',24,firstY-(i-1)*30)
  line:SetBackdrop(backdrop);line:SetBackdropColor(.06,.08,.105,1);line:SetBackdropBorderColor(.10,.15,.20)
  line:SetHighlightTexture('Interface\\Buttons\\ButtonHilight-Square','ADD')
  line.cells={};line.affixes={}
  for k,col in ipairs(RUN_COLUMNS) do
   local x=col[1]=='DUNGEON' and col[2]+24 or col[2]
   line.cells[k]=text(line,col[1]=='LEVEL' and 12 or 11,x,-7,col[1]=='DUNGEON' and col[3]-24 or col[3])
  end
  line.icon=line:CreateTexture(nil,'ARTWORK');line.icon:SetSize(20,20);line.icon:SetPoint('TOPLEFT',RUN_ICON_X,-4);line.icon:SetTexCoord(.07,.93,.07,.93)
  for k=1,3 do local icon=line:CreateTexture(nil,'ARTWORK');icon:SetSize(18,18);icon:SetPoint('TOPLEFT',RUN_COLUMNS[5][2]+(k-1)*21,-5);line.affixes[k]=icon end
  line:SetScript('OnEnter',function(s)
   local run=s.run;if not run then return end
   local data=LegionKeyHistoryLeaderboard
   GameTooltip:SetOwner(s,'ANCHOR_LEFT');GameTooltip:SetText((run.dungeon.name or '?')..' +'..run.level)
   GameTooltip:AddLine(date('%a %d %b %Y  %H:%M',run.stamp),.8,.85,.9)
   GameTooltip:AddLine(H:Clock(run.seconds)..(run.upgrades>0 and ('  |cff3fbf5ftimed +'..run.upgrades..'|r') or '  |cffe06666over time|r')..string.format('  |  %.1f',run.score),1,1,1)
   for _,m in ipairs(run.members) do GameTooltip:AddDoubleLine(memberText(data,m),m.spec and m.spec.name or '',1,1,1,.7,.75,.8) end
   GameTooltip:Show()
  end)
  line:SetScript('OnLeave',function() GameTooltip:Hide() end)
 end
 return headers,lines
end
-- focusRow: on a player's page, that player comes first among their role's names.
function H:FillRunLine(line,run,rank,focusRow)
 local data=LegionKeyHistoryLeaderboard;line.run=run;line:SetShown(run~=nil)
 if not run then return end
 line.cells[1]:SetText(rank and tostring(rank) or '-')
 line.icon:SetTexture(run.mapID and self:DungeonIcon(run.mapID) or 'Interface\\Icons\\INV_Misc_Map_01')
 line.cells[2]:SetText(run.dungeon.short or '?')
 line.cells[3]:SetText(self:KeyText(run.level,run.upgrades))
 line.cells[4]:SetText((run.upgrades>0 and '' or '|cff888888')..self:Clock(run.seconds)..(run.upgrades>0 and '' or '|r'))
 for k=1,3 do
  local id=run.affixes[k];local icon=line.affixes[k]
  local texture=id and C_ChallengeMode.GetAffixInfo and select(3,C_ChallengeMode.GetAffixInfo(id))
  icon:SetTexture(texture);icon:SetShown(texture~=nil)
 end
 local tank,healer,dps={},{},{}
 for _,m in ipairs(run.members) do
  local role=m.spec and m.spec.role or 'dps'
  local list=role=='tank' and tank or role=='healer' and healer or dps
  if m.row==focusRow then table.insert(list,1,memberText(data,m)) else list[#list+1]=memberText(data,m) end
 end
 self:FitNames(line.cells[6],tank);self:FitNames(line.cells[7],healer);self:FitNames(line.cells[8],dps)
 line.cells[9]:SetText(self:ColoredScore(run.score,true));line.cells[10]:SetText(self:Ago(run.stamp))
end
function H:OpenPlayerRuns(row)
 local data=LegionKeyHistoryLeaderboard;if not data or not data.names or not data.names[row] then return end
 if not self.playerRunsFrame then self:CreatePlayerRuns() end
 local f=self.playerRunsFrame
 f.player=self:LeaderboardEntry(row);f.playerRow=row;f.runs=self:PlayerRuns(row);f.page=1
 f:Show();self:RefreshPlayerRuns();self:Front(f)
end
function H:RefreshPlayerRuns()
 local f=self.playerRunsFrame;if not f then return end
 local data=LegionKeyHistoryLeaderboard;local p=f.player
 local runs=f.runs
 table.sort(runs,function(a,b)
  if f.order=='best' then if a.score~=b.score then return a.score>b.score end end
  return a.stamp>b.stamp
 end)
 local ranks=self:RunRanking().rank
 local c=RAID_CLASS_COLORS and RAID_CLASS_COLORS[classes[p.class]]
 f.title:SetText((c and string.format('|cff%02x%02x%02x',c.r*255,c.g*255,c.b*255) or '')..p.name..'|r  '..p.realm)
 f.status:SetText(self:ColoredScore(p.score)..string.format(' points  |  Rank %s  |  %d runs in the leaderboard file',tostring(self:PlayerRank(p) or '?'),#runs))
 f.orderButton:SetText(f.order=='best' and 'Order: Best' or 'Order: Latest')
 local pages=math.max(1,math.ceil(#runs/PAGE));f.page=math.max(1,math.min(f.page,pages))
 f.pages:SetText(f.page..' / '..pages);f.prev:SetEnabled(f.page>1);f.next:SetEnabled(f.page<pages)
 f.empty:SetShown(#runs==0)
 for i,line in ipairs(f.rows) do
  local run=runs[(f.page-1)*PAGE+i];self:FillRunLine(line,run,run and run.n and ranks[run.n],f.playerRow)
 end
end
function H:CreatePlayerRuns()
 local f=CreateFrame('Frame','LegionKeyHistoryPlayerRuns',UIParent);self.playerRunsFrame=f
 f:SetSize(1040,560);f:SetPoint('CENTER');f:SetScale(self.leaderboardFrame and self.leaderboardFrame:GetScale() or 1);f:SetClampedToScreen(true)
 f:SetFrameStrata('DIALOG');f:SetBackdrop(backdrop);f:SetBackdropColor(.025,.035,.05,1);f:SetBackdropBorderColor(.17,.30,.34);f:EnableMouse(true)
 f:SetMovable(true);f:RegisterForDrag('LeftButton');f:SetScript('OnDragStart',f.StartMoving);f:SetScript('OnDragStop',f.StopMovingOrSizing)
 table.insert(UISpecialFrames,'LegionKeyHistoryPlayerRuns')
 f:HookScript('OnHide',function() H:DropRunCaches() end)
 f.title=text(f,23,22,-18,650,'')
 f.status=text(f,11,24,-51,980)
 f.order='latest'
 f.orderButton=button(f,'Order: Latest',115,755,-20,function() f.order=f.order=='best' and 'latest' or 'best';f.page=1;H:RefreshPlayerRuns() end)
 button(f,'Leaderboard',105,875,-20,function() f:Hide() end)
 button(f,'X',24,994,-20,function() f:Hide() end)
 local _,lines=self:CreateRunLines(f,-90,-108);f.rows=lines
 f.empty=text(f,14,25,-200,980,'No runs for this player in the leaderboard file.');f.empty:SetJustifyH('CENTER')
 text(f,10,24,-521,780,'Runs in the leaderboard file. Rank: the run\'s place among every run of the season. Hover a run for the date and the group.')
 f.prev=button(f,'<',30,880,-515,function() f.page=f.page-1;H:RefreshPlayerRuns() end)
 f.pages=text(f,11,920,-521,65)
 f.next=button(f,'>',30,986,-515,function() f.page=f.page+1;H:RefreshPlayerRuns() end)
 if self.ApplyFont then self:ApplyFont(f) end
 f:Hide()
end
-- The leaderboard's Runs view: every run in the file by run score, for all dungeons or the
-- dungeon tile picked; Latest lists them newest first, each keeping its rank.
function H:RefreshRunBoard(f)
 local data=LegionKeyHistoryLeaderboard or {};local slot=f.dungeon or nil
 local list=f.runOrder=='latest' and self:LatestRuns(slot) or self:RunRanking(slot)
 for _,b in ipairs(f.dungeonTiles or {}) do
  local on=b.slot==(f.dungeon or 0);b:SetBackdropBorderColor(on and .29 or .16,on and .86 or .20,on and .78 or .25)
 end
 f.runOrderButton:SetText(f.runOrder=='latest' and 'Order: Latest' or 'Order: Best')
 local name=slot and data.dungeons and data.dungeons[slot] and data.dungeons[slot].name
 f.status:SetText((data.season or 'No snapshot')..'  |  '..#list..' runs  |  '..(name or 'All dungeons')..'  |  Downloaded '..(data.downloaded or 'never')..self:DownloadedAgo(data.downloaded))
 local pages=math.max(1,math.ceil(#list/PAGE));f.page=math.max(1,math.min(f.page,pages))
 f.pages:SetText(f.page..' / '..pages);f.prev:SetEnabled(f.page>1);f.next:SetEnabled(f.page<pages)
 f.footer:SetText('Every run in the leaderboard file by run score (unofficial). Latest: newest first, each keeping its rank. Hover a run for the group.')
 f.empty:SetText('No runs in the leaderboard file. Run LKH Updater.cmd, then /reload.');f.empty:SetShown(#list==0)
 for i,line in ipairs(f.runLines) do
  local n=list[(f.page-1)*PAGE+i];self:FillRunLine(line,n and historyRun(data,self:RunLine(n)),n and list.rank[n])
 end
end

-- Runs imported before roles were kept: fill in each member's role and class from the
-- leaderboard file, once. Matches on dungeon, level, completion time and clear time.
function H:BackfillImportedRoles()
 local data=LegionKeyHistoryLeaderboard
 if self.rolesBackfilled or not data or not data.historyText or not data.specs or not self.db then return 0 end
 self.rolesBackfilled=true
 local wanted={}
 for _,run in ipairs(self.db.runs) do
  if run.source=='Tauri file' and run.members and run.members[1] and not run.members[1].role and run.id then
   local map,level,stamp,ms=run.id:match('^tauri:(%d+):(%d+):(%d+):(%d+):')
   if map then wanted[map..':'..level..':'..stamp..':'..ms]=run end
  end
 end
 if not next(wanted) then return 0 end
 local filled=0
 for line in data.historyText:gmatch('[^\n]+') do
  local m,level,ms,stamp,_,party=line:match('^(%d+)|(%d+)|(%d+)|(%d+)|([^|]*)|([^|]*)$')
  local info=m and data.historyMaps[tonumber(m)]
  local run=info and wanted[info.mapID..':'..level..':'..stamp..':'..ms]
  if run then
   local byKey={}
   for row,spec in party:gmatch('(%d+):(%d+)') do
    local full=self:LeaderboardFullName(tonumber(row),data);local s=data.specs[tonumber(spec)]
    if full and s then byKey[self:IdentityKey(full)]={role=FILE_ROLES[s.role],class=classes[data.classes[tonumber(row)]]} end
   end
   for _,member in ipairs(run.members) do
    local found=member.name and byKey[self:IdentityKey(member.name)]
    if found then member.role=member.role or found.role;member.class=member.class or found.class end
   end
   filled=filled+1;wanted[info.mapID..':'..level..':'..stamp..':'..ms]=nil
  end
 end
 return filled
end
