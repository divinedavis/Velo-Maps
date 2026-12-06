"""OpenStreetMap `opening_hours` → open now? (owner, 12/6: "a green open text or say it's
closed on each row"). Apple's MapKit gives apps no opening hours, so search rows use the
hours mappers put on OpenStreetMap.

Only the common, unambiguous forms are understood; anything else answers None ("don't
know"), never a guess:
    24/7
    Mo-Fr 09:00-18:00; Sa 10:00-16:00; Su off
    Mo,We,Fr 10:00-14:00,15:00-19:00
    Tu-Su 17:00-02:00            (past midnight: open into the next day)
    10:00-22:00                  (no days = every day)
Rules apply left to right; a later rule replaces earlier ones for the days it names ("Mo-Su
09:00-21:00; Su 10:00-18:00"). Public/school holidays (PH, SH), months, dates, week numbers,
sunrise/sunset, "open end" (+) and comments make the whole value unknown.
"""
import re
from datetime import timedelta

DAYS = ["Mo", "Tu", "We", "Th", "Fr", "Sa", "Su"]
TIME = re.compile(r"^(\d{1,2}):(\d{2})-(\d{1,2}):(\d{2})$")
DAY_RANGE = re.compile(r"^(Mo|Tu|We|Th|Fr|Sa|Su)(?:-(Mo|Tu|We|Th|Fr|Sa|Su))?$")


def _days(selector):
    """'Mo-Fr,Su' → {0,1,2,3,4,6}, or None if it isn't a plain weekday list."""
    out = set()
    for part in selector.split(","):
        m = DAY_RANGE.match(part.strip())
        if not m:
            return None
        a = DAYS.index(m.group(1))
        b = DAYS.index(m.group(2)) if m.group(2) else a
        i = a
        while True:
            out.add(i)
            if i == b:
                break
            i = (i + 1) % 7
    return out


def _spans(text):
    """'09:00-12:00,13:00-02:00' → [(540, 720), (780, 1560)] minutes from midnight (an end
    past midnight goes on past 1440), or None."""
    spans = []
    for part in text.split(","):
        m = TIME.match(part.strip())
        if not m:
            return None
        h1, m1, h2, m2 = (int(x) for x in m.groups())
        if h1 > 24 or h2 > 48 or m1 > 59 or m2 > 59:
            return None
        start, end = h1 * 60 + m1, h2 * 60 + m2
        if end <= start:
            end += 1440
        spans.append((start, end))
    return spans


def parse(value):
    """→ {weekday: [(start, end), …]} for all 7 days (an empty list = closed), or None."""
    if not value or len(value) > 300:
        return None
    v = value.strip()
    if v == "24/7":
        return {d: [(0, 1440)] for d in range(7)}
    if re.search(r"PH|SH|\+|\"|sunrise|sunset|dawn|dusk|week|Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec|\d{4}|\[", v):
        return None
    week = {d: [] for d in range(7)}
    # Rules end at ";" or "||", and also at a comma between a time and the next day
    # ("Mo-Sa 11:00-19:00, Su 12:00-18:00" — common on OpenStreetMap), but not at the commas
    # of a day list ("Mo,We,Fr").
    for rule in re.split(r"\s*(?:;|\|\|)\s*|(?<=\d),\s*(?=(?:Mo|Tu|We|Th|Fr|Sa|Su)\b)|(?<=off),\s*", v):
        if not rule:
            continue
        rule = re.sub(r"\s*,\s*", ",", rule)
        parts = rule.split()
        if len(parts) == 1:
            days, rest = set(range(7)), parts[0]
        elif len(parts) == 2:
            days, rest = _days(parts[0]), parts[1]
        else:
            return None
        if days is None:
            return None
        if rest in ("off", "closed"):
            spans = []
        elif rest == "24/7" or rest == "00:00-24:00":
            spans = [(0, 1440)]
        else:
            spans = _spans(rest)
            if spans is None:
                return None
        for d in days:
            week[d] = list(spans)
    return week


def _clock(minutes):
    h, m = divmod(minutes % 1440, 60)
    suffix = "AM" if h < 12 else "PM"
    h = h % 12 or 12
    return f"{h} {suffix}" if m == 0 else f"{h}:{m:02d} {suffix}"


def status(value, now):
    """{"open": bool, "until": "9 PM"} / {"open": False, "opens": "10 AM", "day": "Tue"}
    for the hours text at local time `now`, or None when the hours aren't understood."""
    week = parse(value)
    if week is None:
        return None
    if all(s == [(0, 1440)] for s in week.values()):
        return {"open": True, "until": None, "allDay": True}
    day, minute = now.weekday(), now.hour * 60 + now.minute
    # Open now: a span today, or one from yesterday that runs past midnight.
    for d, offset in ((day, 0), ((day - 1) % 7, 1440)):
        for start, end in week[d]:
            if start <= minute + offset < end:
                return {"open": True, "until": _clock(end - offset)}
    # Closed: the next opening within a week.
    for ahead in range(0, 8):
        d = (day + ahead) % 7
        for start, _ in sorted(week[d]):
            if ahead == 0 and start <= minute:
                continue
            when = now.replace(hour=0, minute=0) + timedelta(days=ahead, minutes=start)
            out = {"open": False, "opens": _clock(start)}
            if ahead == 1:
                out["day"] = "tomorrow"
            elif ahead > 1:
                out["day"] = when.strftime("%a")
            return out
    return {"open": False, "opens": None}
