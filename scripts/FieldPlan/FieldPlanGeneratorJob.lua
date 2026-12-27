-- [morceau] Job : calcul étalé sur plusieurs images, reprise et nouvel essai. Suite de FieldPlanGenerator.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then FPPlan = nil end -- [morceau]
local fpp = FarmPilotParts.FieldPlanGenerator -- [morceau]
local run = fpp.run -- [morceau]
FPPlan.REPLAY_BUDGET_MS = 10 -- ms de calcul par image au moins (rejouer la suite coûte : un budget plus court n'avance pas)

-- ------------------------------------------------------------------------------------------------------------
-- Fonctions principales : job étalé
-- ------------------------------------------------------------------------------------------------------------
local Job = {}
Job.__index = Job

-- (30/11, 1.4.6.8 champ 13 : jeu figé 38 s, « prêt en 1 images » pour TOUS les plans en jeu) en jeu, la pause du calcul
-- étalé n'était jamais faite : elle dépendait de coroutine.isyieldable(), qui ne dit pas oui en jeu. Pause permise
-- aussi dans une coroutine du calcul (FPPlan.ownThreads) quand une pause simple a été vérifiée possible (yieldWorks).
FPPlan.ownThreads = setmetatable({}, { __mode = "k" })
function FPPlan.yieldWorks()
    if FPPlan.yieldOk == nil then
        local ok = false
        if coroutine ~= nil and coroutine.create ~= nil and coroutine.yield ~= nil then
            local okC, co = pcall(coroutine.create, function()
                coroutine.yield()
            end)
            if okC and co ~= nil then
                local okR = pcall(coroutine.resume, co)
                ok = okR and coroutine.status(co) == "suspended"
            end
        end
        FPPlan.yieldOk = ok
    end
    return FPPlan.yieldOk
end

function FPPlan.canPause()
    if coroutine == nil or coroutine.running == nil then
        return false
    end
    if coroutine.isyieldable ~= nil then
        local ok, y = pcall(coroutine.isyieldable)
        if ok and y then
            return true
        end
    end
    local co = coroutine.running()
    return co ~= nil and FPPlan.ownThreads[co] == true and FPPlan.yieldWorks()
end

-- journal (une fois) : ce que le jeu permet pour le calcul étalé
-- (30/11 soir) écrite à chaque calcul : la ligne unique pouvait partir avant l'ouverture du journal
function FPPlan.logPauseSupport()
    local isy = "absent"
    if coroutine ~= nil and coroutine.isyieldable ~= nil then
        local ok, y = pcall(coroutine.isyieldable)
        isy = ok and tostring(y) or ("erreur " .. tostring(y))
    end
    FPPlan.log("calcul étalé : coroutine %s, isyieldable %s, pause simple %s, pause dans un pcall %s, pause permise ici %s",
        coroutine ~= nil and "oui" or "non", isy, tostring(FPPlan.yieldWorks()), tostring(FPPlan.yieldInPcall()), tostring(FPPlan.canPause()))
end

function FPPlan.newJob(input)
    local job = setmetatable({ input = input, done = false, plan = nil, reason = nil, progress = 0 }, Job)
    job.hash = FPPlan.hashInput(input or {})
    job.used = 0
    job.budget = FPPlan.DEFAULT_BUDGET
    job.clock = nil
    job.t0 = 0
    local function tick(n)
        job.used = job.used + (n or 1)
        job.ops = (job.ops or 0) + (n or 1)
        if job.co ~= nil and FPPlan.canPause() then
            if job.clock ~= nil then
                if job.used >= 200 then
                    job.used = 0
                    if (job.clock() - job.t0) * 1000 >= job.budget or job.ops >= FPPlan.MAX_OPS_STEP then
                        coroutine.yield()
                    end
                end
            elseif job.used >= job.budget then
                coroutine.yield()
            end
        end
    end
    job.fn = function()
        run(job, tick)
        FPPlan.retryIfMissed(job, tick)
    end
    job.runFn = function()
        run(job, tick)
    end
    return job
end

-- (28/11) règle : un plan qui laisse plus de 5 % du champ non fait n'est pas accepté tel quel ; autre essai avec
-- les coins de fourrière droits (l'outil va jusqu'au coin) ; le meilleur des deux est gardé
FPPlan.MISSED_MAX_SHARE = 0.05
-- (28/11) tolérance : après les autres essais, un plan jusqu'à 7,5 % non fait est accepté ; au-delà, jamais tel quel :
-- dernier essai coins droits ET un tour de moins ensemble, puis ATTENTION au journal
FPPlan.MISSED_TOLERANCE = 0.075

local function missedShare(plan)
    local cov = plan ~= nil and plan.coverage or nil
    local field = cov ~= nil and tonumber(cov.field) or 0
    if field <= 0 then
        return 0
    end
    return (tonumber(cov.missed) or 0) / field
end

-- autres essais possibles pour ce calcul (voir FPPlan.retryIfMissed)
function FPPlan.retryList(input)
    -- autres essais, dans l'ordre : coins droits (réglage « auto » seulement), un tour de fourrière de moins (petit
    -- champ où les tours ajoutés pour le demi-tour mangent le centre)
    local tries = {}
    if input.vine ~= nil then
        return tries -- (01/12) vigne : ni coin ni fourrière à changer
    end
    if input.cornerStyle == nil or input.cornerStyle == "auto" then
        tries[#tries + 1] = { what = "coins de fourrière droits", set = function(t) t.cornerStyle = "droit" end }
    end
    local hc = math.floor(tonumber(input.headlandCount) or 0)
    local hMin = math.floor(tonumber(input.minHeadlands) or 0)
    if FPPlanPreview ~= nil and FPPlanPreview.minHeadlands ~= nil and (input.harvest == true or input.entrySquare == true or input.chopper == true or input.pipeSide ~= nil
        or input.kind == "recolte") then
        local wMax = 0
        for _, v in ipairs(input.vehicles or {}) do
            wMax = math.max(wMax, tonumber(v.width) or 0)
        end
        hMin = math.max(hMin, FPPlanPreview.minHeadlands("recolte", wMax)) -- (29/11) récolte de moins de 5 m : jamais sous 4 tours
    end
    if input.rootEntry == true and FPPlanPreview ~= nil then
        hMin = math.max(hMin, tonumber(FPPlanPreview.ROOT_HEADLANDS) or 0) -- [FP arracheuse-fourriere-6-tours] jamais sous 6 tours
    end
    if hc > math.max(2, hMin) then -- [FP Fourriere-4-tours 1.4.4.1] jamais sous le minimum
        tries[#tries + 1] = { what = string.format("%d tours de fourrière au lieu de %d", hc - 1, hc), set = function(t) t.headlandCount = hc - 1 end }
        if #tries == 2 then
            tries[#tries + 1] = { what = string.format("coins droits et %d tours de fourrière", hc - 1), last = true,
                set = function(t) t.cornerStyle = "droit"; t.headlandCount = hc - 1 end }
        end
    end
    return tries
end

function FPPlan.retryIfMissed(job, tick)
    local best = job.plan
    local share = missedShare(best)
    if best == nil or share <= FPPlan.MISSED_MAX_SHARE then
        return
    end
    local input = job.input
    local tries = FPPlan.retryList(input)
    if #tries == 0 or not FPPlan.canYieldProtected() then -- (30/11) en jeu aussi (FPPlan.pcallYield)
        FPPlan.log("ATTENTION plan : %.1f %% du champ non fait (plus de %d %%) : pas d'autre essai possible",
            share * 100, FPPlan.MISSED_MAX_SHARE * 100)
        return
    end
    for _, try in ipairs(tries) do
        if try.last and share <= FPPlan.MISSED_TOLERANCE then
            break -- dans la tolérance : pas de dernier essai
        end
        FPPlan.log("plan : %.1f %% du champ non fait (plus de %d %%) : nouvel essai, %s", share * 100, FPPlan.MISSED_MAX_SHARE * 100, try.what)
        local again = {}
        for k, v in pairs(input) do
            again[k] = v
        end
        try.set(again)
        job.input = again
        job.plan = nil
        local ok = FPPlan.pcallYield(run, job, tick) -- calcul étalé : pauses possibles dans l'essai protégé (30/11 : en jeu aussi)
        job.input = input
        local other = ok and job.plan or nil
        local share2 = missedShare(other)
        if other ~= nil and share2 < share then
            FPPlan.log("plan : %s gardé : %.1f %% non fait (au lieu de %.1f %%)", try.what, share2 * 100, share * 100)
            best, share = other, share2
        else
            FPPlan.log("plan : %s pas mieux (%s)", try.what, other ~= nil and string.format("%.1f %%", share2 * 100) or "échec")
        end
        if share <= FPPlan.MISSED_MAX_SHARE then
            break
        end
    end
    job.plan = best
    if share > FPPlan.MISSED_TOLERANCE then
        FPPlan.log("ATTENTION plan : %.1f %% du champ non fait malgré les autres essais (au-delà de la tolérance de %.1f %%)", share * 100,
            FPPlan.MISSED_TOLERANCE * 100)
    elseif share > FPPlan.MISSED_MAX_SHARE then
        FPPlan.log("plan : %.1f %% du champ non fait, dans la tolérance de %.1f %%", share * 100, FPPlan.MISSED_TOLERANCE * 100)
    end
end

-- (30/11) appel protégé AVEC pauses, même quand le jeu interdit la pause dans un pcall : fn tourne dans une
-- coroutine à elle (coroutine.resume est protégé) ; chaque pause de fn est transmise au calcul étalé. Une erreur de fn
-- reste limitée à cet appel (false, erreur), comme pcall. Hors calcul étalé, ou pause permise dans un pcall : pcall.
local unpackArgs = unpack or table.unpack
function FPPlan.pcallYield(fn, ...)
    if FPPlan.yieldInPcall() or not FPPlan.canPause() then
        return pcall(fn, ...)
    end
    local n, args = select("#", ...), { ... }
    local co = coroutine.create(function()
        return fn(unpackArgs(args, 1, n))
    end)
    FPPlan.ownThreads[co] = true
    local function pack(...)
        return select("#", ...), { ... }
    end
    while true do
        local nr, res = pack(coroutine.resume(co))
        if not res[1] then
            return false, res[2]
        end
        if coroutine.status(co) == "dead" then
            return unpackArgs(res, 1, nr)
        end
        coroutine.yield() -- pause de fn : pause du calcul étalé
    end
end

-- true : le calcul étalé peut faire des pauses dans un appel protégé (pcall en banc, FPPlan.pcallYield en jeu)
function FPPlan.canYieldProtected()
    return FPPlan.yieldInPcall() or FPPlan.canPause()
end

-- avance d'un pas ; renvoie true quand le calcul est fini (réussi ou non)
function Job:step(budget, clock)
    if self.done then
        return true
    end
    self.budget = budget or FPPlan.DEFAULT_BUDGET
    self.clock = clock
    self.used = 0
    self.ops = 0
    if clock ~= nil then
        self.t0 = clock()
    end
    local ok, err
    if coroutine == nil and not self.oneShot then
        return self:stepReplay(clock) -- (30/11 soir) calcul étalé sans coroutine
    elseif coroutine == nil then
        ok, err = pcall(self.fn)
        self.done = true
    else
        if self.co == nil then
            self.co = coroutine.create(function()
                FPPlan.logPauseSupport()
                self.fn()
            end)
            FPPlan.ownThreads[self.co] = true
        end
        ok, err = coroutine.resume(self.co)
        if coroutine.status(self.co) == "dead" then
            self.done = true
        end
    end
    if not ok then
        self.done = true
        self.plan = nil
        if type(err) == "table" and err.reason ~= nil then
            self.reason = err.reason
        else
            self.reason = "erreur de calcul : " .. tostring(err)
            FPPlan.log("erreur de calcul : %s", tostring(err))
        end
    end
    return self.done
end

-- (30/11 soir) calcul étalé sans coroutine : un pas par image (voir FPPlan.memoCall)
-- étapes : « debut » (fourrières, angle, lignes : une image), « suite » (ordre et demi-tours, rejouée), puis les
-- autres essais d'un plan à plus de 5 % non fait (FPPlan.retryList), chacun avec son début et sa suite
function Job:stepReplay(clock)
    if FPPlan.vineObstJob ~= nil then
        pcall(FPPlan.vineObstStep)
    end
    local t0 = clock ~= nil and clock() or nil
    local done = self:stepReplay0(clock)
    local st = self.replay
    if t0 ~= nil and st ~= nil then
        local ms = (clock() - t0) * 1000
        st.sumMs = (st.sumMs or 0) + ms
        if ms > (st.maxMs or 0) then
            st.maxMs = ms
        end
        if done then
            FPPlan.log("calcul étalé : %.1f s de calcul en tout, image la plus longue %.0f ms", st.sumMs / 1000, st.maxMs or 0)
        end
    end
    return done
end

function Job:stepReplay0(clock)
    local st = self.replay
    if st == nil then
        st = { phase = "debut", frames = 0, input0 = self.input }
        self.replay = st
        FPPlan.log("calcul étalé : pas de coroutine dans le jeu, calcul par unités rejouées")
    end
    st.frames = st.frames + 1
    local function fail(err)
        FPPlan.rp = nil
        self.done = true
        self.plan = nil
        if type(err) == "table" and err.reason ~= nil then
            self.reason = err.reason
        else
            self.reason = "erreur de calcul : " .. tostring(err)
            FPPlan.log("erreur de calcul : %s", tostring(err))
        end
        return true
    end
    local function finishAll(best, share)
        self.input = st.input0
        self.plan = best
        if st.tries ~= nil then
            if share > FPPlan.MISSED_TOLERANCE then
                FPPlan.log("ATTENTION plan : %.1f %% du champ non fait malgré les autres essais (au-delà de la tolérance de %.1f %%)", share * 100,
                    FPPlan.MISSED_TOLERANCE * 100)
            elseif share > FPPlan.MISSED_MAX_SHARE then
                FPPlan.log("plan : %.1f %% du champ non fait, dans la tolérance de %.1f %%", share * 100, FPPlan.MISSED_TOLERANCE * 100)
            end
        end
        FPPlan.log("calcul étalé : fini en %d image(s), %d unité(s)%s", st.frames, st.units or 0,
            (st.diverged or 0) > 0 and string.format(", %d reprise(s) de déroulement", st.diverged) or "")
        self.done = true
        return true
    end
    -- essai suivant de la liste (ou fin) ; best/share : meilleur plan jusqu'ici
    local function nextTry()
        while true do
            st.tryIndex = (st.tryIndex or 0) + 1
            local try = st.tries[st.tryIndex]
            if try == nil or st.share <= FPPlan.MISSED_MAX_SHARE or (try.last and st.share <= FPPlan.MISSED_TOLERANCE) then
                return finishAll(st.best, st.share)
            end
            FPPlan.log("plan : %.1f %% du champ non fait (plus de %d %%) : nouvel essai, %s", st.share * 100, FPPlan.MISSED_MAX_SHARE * 100, try.what)
            local again = {}
            for k, v in pairs(st.input0) do
                again[k] = v
            end
            try.set(again)
            self.input = again
            self.plan = nil
            st.try = try
            st.phase = "debut"
            return false
        end
    end
    -- un run (début + suite) vient de finir (plan ou échec d'un autre essai)
    local function runDone(ok)
        if st.tries == nil then
            -- premier calcul
            local best = self.plan
            local share = missedShare(best)
            if best == nil or share <= FPPlan.MISSED_MAX_SHARE then
                return finishAll(best, share)
            end
            local tries = FPPlan.retryList(st.input0)
            if #tries == 0 then
                FPPlan.log("ATTENTION plan : %.1f %% du champ non fait (plus de %d %%) : pas d'autre essai possible",
                    share * 100, FPPlan.MISSED_MAX_SHARE * 100)
                return finishAll(best, share)
            end
            st.tries, st.best, st.share = tries, best, share
            return nextTry()
        end
        local other = ok and self.plan or nil
        local share2 = missedShare(other)
        if other ~= nil and share2 < st.share then
            FPPlan.log("plan : %s gardé : %.1f %% non fait (au lieu de %.1f %%)", st.try.what, share2 * 100, st.share * 100)
            st.best, st.share = other, share2
        else
            FPPlan.log("plan : %s pas mieux (%s)", st.try.what, other ~= nil and string.format("%.1f %%", share2 * 100) or "échec")
        end
        return nextTry()
    end

    if st.phase == "debut" then
        self.cont = nil
        st.rp = { level = { seq = 0, memo = {} }, fresh = 0, job = self } -- (01/12) job : avancement (O.region)
        local ok, err = pcall(self.runFn)
        if not ok then
            if st.tries == nil then
                return fail(err)
            end
            return runDone(false)
        end
        if self.cont == nil then
            return runDone(true) -- fini sans suite
        end
        st.phase = "suite"
        return false
    end
    -- suite : rejouée, les unités finies gardées
    local rp = st.rp
    rp.level.seq = 0
    rp.fresh = 0
    rp.clock = clock
    rp.t0 = clock ~= nil and clock() or 0
    rp.budget = math.max(self.budget or 0, FPPlan.REPLAY_BUDGET_MS)
    rp.buf = {}
    FPPlan.rp = rp
    local ok, err = pcall(self.cont)
    FPPlan.rp = nil
    if not (not ok and err == FPPlan.PAUSE) then
        FPPlan.flushLogs(rp.buf)
    end
    rp.buf = nil
    st.units = (st.units or 0) + (rp.units or 0)
    rp.units = 0
    st.diverged = (st.diverged or 0) + (rp.diverged or 0)
    rp.diverged = 0
    if not ok and err == FPPlan.PAUSE then
        return false
    end
    self.cont = nil
    st.rp = nil
    if not ok then
        if st.tries == nil then
            return fail(err)
        end
        return runDone(false)
    end
    return runDone(true)
end

function Job:result()
    if not self.done then
        return nil, "calcul en cours"
    end
    if self.plan == nil then
        return nil, self.reason or "aucun plan"
    end
    return self.plan
end

-- (28/11) pause possible dans un pcall (catalogue des manœuvres, appelé protégé) : vérifié une fois ; sinon le
-- catalogue ne fait jamais de pause (une pause refusée y casserait la manœuvre)
function FPPlan.yieldInPcall()
    if FPPlan.yieldPcallOk == nil then
        local ok = false
        if coroutine ~= nil and coroutine.create ~= nil then
            local co = coroutine.create(function()
                pcall(coroutine.yield)
            end)
            local okR = pcall(coroutine.resume, co)
            ok = okR and coroutine.status(co) == "suspended"
        end
        FPPlan.yieldPcallOk = ok
    end
    return FPPlan.yieldPcallOk
end

-- raccourci : tout le calcul d'un coup (tests, petits champs)
function FPPlan.generate(input)
    local job = FPPlan.newJob(input)
    job.oneShot = true
    local guard = 0
    while not job:step(100000) and guard < 100000 do
        guard = guard + 1
    end
    return job:result()
end
