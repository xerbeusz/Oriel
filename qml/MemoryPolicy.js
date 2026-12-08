.pragma library
function eligible(facts) {
    return (
        facts.enabled &&
        facts.canFreeze &&
        facts.frozen &&
        facts.recommendedDiscard &&
        !facts.visible &&
        !facts.activeTab &&
        !facts.privateTab &&
        !facts.pinned &&
        !facts.error &&
        !facts.sensitiveOperation &&
        facts.webPage &&
        facts.frozenSince > 0
    );
}

function choose(candidates, now, pressure) {
    // Normal: two minutes to freeze, then eight more to discard.
    let minimumAge = 480000;
    if (pressure === 2) {
        minimumAge = 0;
    } else if (pressure === 1) {
        minimumAge = 30000;
    }

    let oldest = null;
    for (const candidate of candidates) {
        if (!candidate || !candidate.mayDeepSleep) {
            continue;
        }
        if (candidate.frozenSince <= 0 || now - candidate.frozenSince < minimumAge) {
            continue;
        }
        if (!oldest || candidate.frozenSince < oldest.frozenSince) {
            oldest = candidate;
        }
    }
    return oldest;
}
