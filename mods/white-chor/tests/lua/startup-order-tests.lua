-- The native loader can preload optional modules before creating C.server.
-- require() then returns cached modules without replaying their installers.
local C=GloomBoxWhiteChor
assert(C.server.populationInstalled,'Processions must install first')
assert(C.world.presenceInstalled,'Presence must install after Processions')
assert(C.server.recruitmentInstalled,'Recruitment must install after Presence')
assert(C.server.societyInstalled,'Society must install after Recruitment')
assert(C.server.observersInstalled,'Observers must install after Society')
assert(C.server.plannerInstalled,'Planner must install after all scene wrappers')
assert(C.defense.installed,'Defense must install when its module was preloaded')
assert(C.city.installed,'City must install after Defense, including preloaded modules')
assert(C.caravans.installed,'Caravans must install after City, including cached module startup')
assert(C.background.installed,'Background planner installs after Caravans even when preloaded')
assert(C.rhythm.installed,'Rhythm installs last, including preloaded startup')
assert(C.pacts.installed and C.market.installed and C.council.installed,'Interactions install after Rhythm when preloaded')
local begin,step,tick=C.server.begin,C.world.step,C.server.sceneTick
C.installProcessions(); C.installPresence(); C.installRecruitment()
C.installSociety(); C.installObservers()
C.installPlanner()
C.installCity()
C.installCaravans()
C.installBackground()
C.installRhythm()
C.installPacts(); C.installMarket(); C.installCouncil()
assert(begin==C.server.begin and step==C.world.step and tick==C.server.sceneTick,
    'Repeated initialization must not wrap controllers again')
