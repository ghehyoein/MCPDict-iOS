"""Adapt the pinned IPA2Tract output before Tract2Vox renders it."""


def close_oral_i(tract, events, opening):
    # M27 maps normalized [-1, 1] onto [-0.1, 1.5] for velic opening.
    # Zero physical opening is -0.875. Leave marked vowels and other
    # segments alone, and ramp across the two frames next to a nasal.
    def nasal(event):
        return event.ipa.startswith(tuple("mnŋɲɳɱɴȵ")) or "̃" in event.ipa + event.raw_label

    for index, event in enumerate(events):
        if event.ipa != 'i' or event.raw_label:
            continue
        start, end = round(event.start_sec * 50), round(event.end_sec * 50)
        onset = index > 0 and nasal(events[index - 1])
        coda = index + 1 < len(events) and nasal(events[index + 1])
        for frame in range(start, end):
            weight = min(3, frame - start + 1 if onset else 3, end - frame if coda else 3) / 3
            current = tract[frame, opening]
            if current > -0.90:
                tract[frame, opening] = current + weight * (-0.90 - current)


def install():
    import render
    from kf_ipa_synth.phonetics import KF26_INDEX

    original = render.motion

    def motion(tract, events, bank):
        original(tract, events, bank)
        close_oral_i(tract, events, KF26_INDEX["VO"])

    render.motion = motion
