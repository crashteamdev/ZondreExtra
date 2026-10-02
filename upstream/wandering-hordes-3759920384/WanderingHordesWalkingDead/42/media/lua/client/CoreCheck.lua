local function CoreCheck()
    if WanderingHordesCoreStatus ~= "work" then
        ShowModNotice()
    end
end

Events.OnGameStart.Add(CoreCheck)