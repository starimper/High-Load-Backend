"""Generates the pool of snippet bodies used by the load scripts (deterministic, English-like text).
Sizes are log-normal: median 800 B, sigma 1.2, clamped to 30 B .. 64,000 B (the 64 KB inline limit from SIS #1)."""
import csv, math, random, sys

WORDS = ("the of and to in is that for it as with was on be by this are at from or have an not but they which you one all were her she "
         "there their will each about how up out them then many some so these would into has more two like him see time could no make than "
         "first been its who now people my made over did down only way find use may water long little very after words called just where "
         "most know get through back much before go good new write our me man too any day same right look think also around another came "
         "come work three word must because does part even place well such here take why help put different away again off went old number "
         "great tell men say small every found still between name should home big give air line set own under read last never us left end "
         "along while might next sound below saw something thought both few those always looked show large often together asked house world "
         "going want school important until form food keep children feet land side without boy once animal life enough took sometimes four "
         "head above kind began almost live page got earth need far hand high year mother light country father let night picture being study "
         "second soon story since white ever paper hard near sentence better best across during today however sure knew try told young sun "
         "thing whole hear example heard several change answer room sea against top turned learn point city play toward five using himself "
         "usually money seen car morning public static void class return import String int if else for while try catch").split()

def body(rnd, size):
    parts, n, line = [], 0, 0
    while n < size:
        w = rnd.choice(WORDS)
        parts.append(w); n += len(w) + 1; line += len(w) + 1
        if line > 70:
            parts.append("\n"); n += 1; line = 0
    return " ".join(parts).replace(" \n ", "\n")[:size]

def main(path, count=4000):
    rnd = random.Random(42)
    sizes = []
    with open(path, "w", newline="") as f:
        w = csv.writer(f)
        for i in range(1, count + 1):
            size = int(min(64000, max(30, rnd.lognormvariate(math.log(800), 1.2))))
            b = body(rnd, size)
            sizes.append(len(b))
            w.writerow([i, b])
    sizes.sort()
    print("bodies", count, "mean", sum(sizes) // count, "median", sizes[count // 2], "p99", sizes[int(count * .99)], "max", sizes[-1])

main(sys.argv[1])
