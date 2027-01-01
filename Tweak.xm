#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <substrate.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <QuartzCore/QuartzCore.h>
#import <dlfcn.h>
#import <malloc/malloc.h>
#import "engine.h"
#import "maia.h"

#define CH_ACCENT [UIColor colorWithRed:0.49 green:0.66 blue:0.32 alpha:1.0]

#define PREF_ELO     @"ChessAssist_ELO"
#define PREF_ENABLED @"ChessAssist_Enabled"
#define PREF_SHOWN   @"ChessAssist_CreditShown"
#define PREF_CREDIT2 @"ChessAssist_CreditShown2"
#define PREF_WINPCT  @"ChessAssist_WinPct"
#define PREF_ARROWS  @"ChessAssist_ArrowCount"
#define PREF_ALPHA   @"ChessAssist_ArrowAlpha"
#define PREF_THICK   @"ChessAssist_ArrowThick"
#define PREF_EVALCLR @"ChessAssist_ArrowEvalColor"
#define PREF_QUALITY @"ChessAssist_TrackQuality"
#define PREF_EVALLBL @"ChessAssist_EvalLabels"
#define PREF_EVALBAR @"ChessAssist_EvalBar"
#define PREF_USEMAIA @"ChessAssist_UseMaia"
#define PREF_AUTOPLAY @"ChessAssist_AutoPlay"
#define PREF_APDELAY  @"ChessAssist_AutoPlayDelay"
#define PREF_APJITEN  @"ChessAssist_AutoPlayJitterEnabled"
#define PREF_APJITRNG @"ChessAssist_AutoPlayJitterRange"
#define PREF_AP2ND    @"ChessAssist_AutoPlaySecondBest"
#define PREF_AP2NDPCT @"ChessAssist_AutoPlaySecondBestPct"
#define DEFAULT_ELO  800

static NSInteger gElo     = DEFAULT_ELO;
static BOOL      gEnabled = YES;
static NSString *gLastFen = nil;
static NSString *gPendingFen = nil;
static BOOL      gFetching = NO;
static NSDate   *gLastFetch = nil;
static __weak id gOnlineGame = nil;
static NSDate   *gLoadTime = nil;
static NSInteger gMyColor = -1;
static double    gLastEval = 0;
static BOOL      gHasEval  = NO;
static int       gForcedFlip = -1;
static BOOL      gShowWinPct = NO;
static NSInteger gArrowCount = 1;
static CGFloat   gArrowAlpha = 0.7;
static CGFloat   gArrowThick = 1.0;
static BOOL      gArrowEvalColor = YES;
static BOOL      gTrackQuality = YES;
static NSString *gQualFen = nil;
static double    gQualWhiteEval = 0;
static BOOL      gQualHave = NO;
static NSString *gLastQualDone = nil;
static double    gAccSum = 0;
static int       gAccCount = 0;
static NSString *gLastMoveQuality = nil;
static BOOL      gPuzzleCtx = NO;

enum { Q_BRILLIANT, Q_GREAT, Q_BEST, Q_EXCELLENT, Q_GOOD, Q_INACC, Q_MISS, Q_MISTAKE, Q_BLUNDER, Q_COUNT };
static int    gQ[Q_COUNT] = {0};
static double gQual2ndWhite = 0;
static BOOL   gQualHave2nd = NO;
static BOOL gShowEvalLabels = YES;
static BOOL gUseMaia = NO;
static BOOL gAutoPlay = NO;
static double gAutoPlayDelay = 0.15;
static BOOL gAutoPlayJitterEnabled = NO;
static double gAutoPlayJitterRange = 1.0;
static BOOL gAutoPlaySecondBest = NO;
static NSInteger gAutoPlaySecondBestPct = 10;
static NSString *gLastAutoPlayed = nil;
static NSMutableString *gUciSeq = nil;
static NSString *gPgnStartFen = nil;
static BOOL gShowEvalBar = YES;
static BOOL gBarHave = NO;
static double gBarWhiteEval = 0;
static BOOL gBarIsMate = NO;
static int gBarMateWhite = 0;
static BOOL gSkipNextTap = NO;

static NSMutableArray *gLog;
static NSString *gLogPath = nil;
static void dbg(NSString *msg) {
    if (!gLog) gLog = [NSMutableArray array];
    NSString *line = [NSString stringWithFormat:@"[%@] %@",
        [NSDateFormatter localizedStringFromDate:[NSDate date]
            dateStyle:NSDateFormatterNoStyle timeStyle:NSDateFormatterMediumStyle], msg];
    [gLog addObject:line];
    while (gLog.count > 200) [gLog removeObjectAtIndex:0];

    static dispatch_once_t once;
    dispatch_once(&once, ^{
        gLogPath = [[NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject]
                    stringByAppendingPathComponent:@"chessassist.log"];
        [@"" writeToFile:gLogPath atomically:NO encoding:NSUTF8StringEncoding error:nil];
    });
    if (gLogPath) {
        FILE *fp = fopen(gLogPath.fileSystemRepresentation, "a");
        if (fp) { fputs([line UTF8String], fp); fputc('\n', fp); fclose(fp); }
    }
}

static void savePrefs(void) {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    [d setInteger:gElo forKey:PREF_ELO];
    [d setBool:gEnabled forKey:PREF_ENABLED];
    [d setBool:gShowWinPct forKey:PREF_WINPCT];
    [d setInteger:gArrowCount forKey:PREF_ARROWS];
    [d setDouble:gArrowAlpha forKey:PREF_ALPHA];
    [d setDouble:gArrowThick forKey:PREF_THICK];
    [d setBool:gArrowEvalColor forKey:PREF_EVALCLR];
    [d setBool:gTrackQuality forKey:PREF_QUALITY];
    [d setBool:gShowEvalLabels forKey:PREF_EVALLBL];
    [d setBool:gUseMaia forKey:PREF_USEMAIA];
    [d setBool:gAutoPlay forKey:PREF_AUTOPLAY];
    [d setDouble:gAutoPlayDelay forKey:PREF_APDELAY];
    [d setBool:gShowEvalBar forKey:PREF_EVALBAR];
    [d setBool:gAutoPlayJitterEnabled forKey:PREF_APJITEN];
    [d setDouble:gAutoPlayJitterRange forKey:PREF_APJITRNG];
    [d setBool:gAutoPlaySecondBest forKey:PREF_AP2ND];
    [d setInteger:gAutoPlaySecondBestPct forKey:PREF_AP2NDPCT];
    [d synchronize];
}

static void loadPrefs(void) {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    if ([d objectForKey:PREF_ELO]) gElo = [d integerForKey:PREF_ELO];
    if ([d objectForKey:PREF_ENABLED]) gEnabled = [d boolForKey:PREF_ENABLED];
    if ([d objectForKey:PREF_WINPCT]) gShowWinPct = [d boolForKey:PREF_WINPCT];
    if ([d objectForKey:PREF_ARROWS]) gArrowCount = [d integerForKey:PREF_ARROWS];
    if ([d objectForKey:PREF_ALPHA])  gArrowAlpha = [d doubleForKey:PREF_ALPHA];
    if ([d objectForKey:PREF_THICK])  gArrowThick = [d doubleForKey:PREF_THICK];
    if ([d objectForKey:PREF_EVALCLR]) gArrowEvalColor = [d boolForKey:PREF_EVALCLR];
    if ([d objectForKey:PREF_QUALITY]) gTrackQuality = [d boolForKey:PREF_QUALITY];
    if ([d objectForKey:PREF_EVALLBL]) gShowEvalLabels = [d boolForKey:PREF_EVALLBL];
    if ([d objectForKey:PREF_USEMAIA]) gUseMaia = [d boolForKey:PREF_USEMAIA];
    if ([d objectForKey:PREF_AUTOPLAY]) gAutoPlay = [d boolForKey:PREF_AUTOPLAY];
    if ([d objectForKey:PREF_APDELAY]) {
        gAutoPlayDelay = [d doubleForKey:PREF_APDELAY];
        if (gAutoPlayDelay < 0) gAutoPlayDelay = 0;
        if (gAutoPlayDelay > 5.0) gAutoPlayDelay = 5.0;
    }
    if ([d objectForKey:PREF_EVALBAR]) gShowEvalBar = [d boolForKey:PREF_EVALBAR];
    if ([d objectForKey:PREF_APJITEN]) gAutoPlayJitterEnabled = [d boolForKey:PREF_APJITEN];
    if ([d objectForKey:PREF_APJITRNG]) {
        gAutoPlayJitterRange = [d doubleForKey:PREF_APJITRNG];
        if (gAutoPlayJitterRange < 0) gAutoPlayJitterRange = 0;
        if (gAutoPlayJitterRange > 2.0) gAutoPlayJitterRange = 2.0;
    }
    if ([d objectForKey:PREF_AP2ND]) gAutoPlaySecondBest = [d boolForKey:PREF_AP2ND];
    if ([d objectForKey:PREF_AP2NDPCT]) gAutoPlaySecondBestPct = [d integerForKey:PREF_AP2NDPCT];
    if (gAutoPlaySecondBestPct < 0) gAutoPlaySecondBestPct = 0;
    if (gAutoPlaySecondBestPct > 50) gAutoPlaySecondBestPct = 50;
    if (gArrowCount < 1) gArrowCount = 1; if (gArrowCount > 3) gArrowCount = 3;
}

static double evalToWinPct(double pawns, BOOL isMate, int mateIn) {
    if (isMate) return mateIn > 0 ? 100.0 : 0.0;
    double cp = pawns * 100.0;
    double w = 50.0 + 50.0 * (2.0 / (1.0 + exp(-0.00368208 * cp)) - 1.0);
    if (w < 0) w = 0; if (w > 100) w = 100;
    return w;
}

static NSInteger eloToDepth(NSInteger elo) {
    if (elo >= 3000) return 20;  if (elo >= 2600) return 18;
    if (elo >= 2400) return 16;  if (elo >= 2200) return 14;
    if (elo >= 2000) return 13;  if (elo >= 1800) return 12;
    if (elo >= 1600) return 11;  if (elo >= 1400) return 10;
    if (elo >= 1200) return 9;   if (elo >= 1000) return 8;
    if (elo >= 700)  return 6;   if (elo >= 500) return 5;
    return 4;
}

static void showQualityToast(NSString *text, UIColor *color);
static void ensureMaiaLoaded(void);
static NSString *buildPGN(void);
static void updateEvalBar(void);
static void removeEvalBar(void);

static NSString *formatEvalLabel(double evalUs, BOOL isMate, int mateIn) {
    if (isMate) return [NSString stringWithFormat:@"M%d", abs(mateIn)];
    if (gShowWinPct) return [NSString stringWithFormat:@"%.0f%%", evalToWinPct(evalUs, NO, 0)];
    return [NSString stringWithFormat:@"%+.1f", evalUs];
}

static NSString *qName(int i) {
    switch (i) {
        case Q_BRILLIANT: return @"Brilliant";  case Q_GREAT:   return @"Great";
        case Q_BEST:      return @"Best";        case Q_EXCELLENT: return @"Excellent";
        case Q_GOOD:      return @"Good";        case Q_INACC:   return @"Inaccuracy";
        case Q_MISS:      return @"Miss";        case Q_MISTAKE: return @"Mistake";
        default:          return @"Blunder";
    }
}
static NSString *qSymbol(int i) {
    switch (i) {
        case Q_BRILLIANT: return @"!!";  case Q_GREAT:   return @"!";
        case Q_BEST:      return @"★";    case Q_EXCELLENT: return @"✓";
        case Q_GOOD:      return @"•";    case Q_INACC:   return @"?!";
        case Q_MISS:      return @"✗";    case Q_MISTAKE: return @"?";
        default:          return @"??";
    }
}
static UIColor *qColor(int i) {
    switch (i) {
        case Q_BRILLIANT: return [UIColor colorWithRed:0.0 green:0.78 blue:0.78 alpha:1];
        case Q_GREAT:     return [UIColor colorWithRed:0.30 green:0.55 blue:0.95 alpha:1];
        case Q_BEST:      return [UIColor systemGreenColor];
        case Q_EXCELLENT: return [UIColor colorWithRed:0.40 green:0.73 blue:0.42 alpha:1];
        case Q_GOOD:      return [UIColor systemTealColor];
        case Q_INACC:     return [UIColor systemYellowColor];
        case Q_MISS:      return [UIColor colorWithRed:0.95 green:0.45 blue:0.20 alpha:1];
        case Q_MISTAKE:   return [UIColor systemOrangeColor];
        default:          return [UIColor systemRedColor];
    }
}

static double moveAccuracy(double winBefore, double winAfter) {
    double wl = winBefore - winAfter; if (wl < 0) wl = 0;
    double a = 103.1668 * exp(-0.04354 * wl) - 3.1669;
    if (a < 0) a = 0; if (a > 100) a = 100;
    return a;
}

static int fenMaterial(NSString *fen, int color) {
    NSString *place = [[fen componentsSeparatedByString:@" "] firstObject];
    int sum = 0;
    for (NSUInteger i = 0; i < place.length; i++) {
        unichar ch = [place characterAtIndex:i];
        BOOL isW = (ch >= 'A' && ch <= 'Z'), isB = (ch >= 'a' && ch <= 'z');
        if (!isW && !isB) continue;
        unichar u = isW ? ch : (unichar)(ch - 32);
        int v = (u=='P')?1 : (u=='N'||u=='B')?3 : (u=='R')?5 : (u=='Q')?9 : 0;
        if ((color == 0 && isW) || (color == 1 && isB)) sum += v;
    }
    return sum;
}

static int classifyMove(double winLoss, BOOL playedBest, BOOL onlyGood, BOOL sacrificed) {
    if (playedBest && sacrificed) return Q_BRILLIANT;
    if (playedBest && onlyGood)   return Q_GREAT;
    if (winLoss <= 0.5)  return Q_BEST;
    if (winLoss <= 2.0)  return Q_EXCELLENT;
    if (winLoss <= 5.0)  return Q_GOOD;
    if (winLoss <= 10.0) return Q_INACC;
    if (winLoss <= 20.0) return Q_MISTAKE;
    return Q_BLUNDER;
}

static void resetAccuracy(void) {
    gAccSum = 0; gAccCount = 0; gLastMoveQuality = nil;
    for (int i = 0; i < Q_COUNT; i++) gQ[i] = 0;
    gQualHave = NO; gQualHave2nd = NO; gLastQualDone = nil;
}

static void noteUserEval(NSString *fen, double whiteEval, BOOL valid,
                         double secondWhite, BOOL have2nd) {
    gQualFen = [fen copy];
    gQualWhiteEval = whiteEval;
    gQualHave = valid;
    gQual2ndWhite = secondWhite;
    gQualHave2nd = have2nd;
}

__attribute__((unused))
static void analyzeUserMove(NSString *oppFen) {
    if (!gTrackQuality || !oppFen.length) return;
    if ([oppFen isEqualToString:gLastQualDone]) return;
    gLastQualDone = [oppFen copy];
    if (!gQualHave || [oppFen isEqualToString:gQualFen] || gMyColor < 0) return;

    double beforeWhite = gQualWhiteEval;
    double secondWhite = gQual2ndWhite;
    BOOL   have2nd     = gQualHave2nd;
    NSString *beforeFen = [gQualFen copy];
    int    userColor   = gMyColor;
    BOOL   stmWhite    = ([oppFen rangeOfString:@" w "].location != NSNotFound);
    NSInteger depth    = MAX(14, eloToDepth(gElo));

    EngineGo([oppFen UTF8String], (int)depth, (int)gElo, 1,
             ^(const EngineLine *lines, int count) {
        BOOL hs   = count > 0 && lines[0].hasScore;
        BOOL mate = count > 0 && lines[0].isMate;
        int  sc   = count > 0 ? lines[0].score : 0;
        if (!hs || mate) return;
        double afterWhite = (sc / 100.0) * (stmWhite ? 1 : -1);
        dispatch_async(dispatch_get_main_queue(), ^{
            double beforeUs = (userColor == 1) ? -beforeWhite : beforeWhite;
            double afterUs  = (userColor == 1) ? -afterWhite  : afterWhite;
            double secondUs = (userColor == 1) ? -secondWhite : secondWhite;

            double winBefore = evalToWinPct(beforeUs, NO, 0);
            double winAfter  = evalToWinPct(afterUs, NO, 0);
            double winLoss   = MAX(0.0, winBefore - winAfter);

            BOOL playedBest = winLoss <= 0.5;
            BOOL onlyGood   = have2nd && (beforeUs - secondUs) >= 1.5;

            int dBefore = fenMaterial(beforeFen, userColor) - fenMaterial(beforeFen, 1 - userColor);
            int dAfter  = fenMaterial(oppFen,    userColor) - fenMaterial(oppFen,    1 - userColor);
            BOOL sacrificed = (dAfter <= -2) && (dAfter < dBefore);

            int cat = classifyMove(winLoss, playedBest, onlyGood, sacrificed);
            gQ[cat]++;
            gAccSum += moveAccuracy(winBefore, winAfter);
            gAccCount++;
            gLastMoveQuality = [NSString stringWithFormat:@"%@ (-%.1f%%)", qName(cat), winLoss];
            showQualityToast([NSString stringWithFormat:@"%@ %@", qSymbol(cat), qName(cat)], qColor(cat));
        });
    });
}

static char gBoard[64];
static int  gSide;
static int  gCastle;
static int  gEp;
static int  gHalf;
static int  gFull;

static void parseFEN(NSString *fen) {
    memset(gBoard, ' ', 64);
    gSide = 0; gCastle = 0; gEp = -1; gHalf = 0; gFull = 1;
    if (!fen.length) fen = @"rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1";
    NSArray *parts = [fen componentsSeparatedByString:@" "];
    NSString *placement = parts[0];
    int sq = 56;
    for (NSUInteger i = 0; i < placement.length; i++) {
        unichar c = [placement characterAtIndex:i];
        if (c == '/') { sq -= 16; }
        else if (c >= '1' && c <= '8') { sq += (c - '0'); }
        else { if (sq >= 0 && sq < 64) gBoard[sq] = (char)c; sq++; }
    }
    if (parts.count > 1) gSide = [[parts[1] lowercaseString] isEqualToString:@"b"] ? 1 : 0;
    if (parts.count > 2) {
        NSString *cas = parts[2];
        if ([cas containsString:@"K"]) gCastle |= 1;
        if ([cas containsString:@"Q"]) gCastle |= 2;
        if ([cas containsString:@"k"]) gCastle |= 4;
        if ([cas containsString:@"q"]) gCastle |= 8;
    }
    if (parts.count > 3 && ![parts[3] isEqualToString:@"-"]) {
        NSString *ep = parts[3];
        if (ep.length >= 2) {
            int file = [ep characterAtIndex:0] - 'a';
            int rank = [ep characterAtIndex:1] - '1';
            if (file >= 0 && file < 8 && rank >= 0 && rank < 8) gEp = rank * 8 + file;
        }
    }
    if (parts.count > 4) gHalf = [parts[4] intValue];
    if (parts.count > 5) gFull = [parts[5] intValue];
}

static void applyMove(int from, int to, char promo) {
    if (from < 0 || from > 63 || to < 0 || to > 63) return;
    char piece = gBoard[from];
    char captured = gBoard[to];
    gBoard[from] = ' ';
    if ((piece == 'P' || piece == 'p') && to == gEp) {
        int capSq = (piece == 'P') ? to - 8 : to + 8;
        if (capSq >= 0 && capSq < 64) gBoard[capSq] = ' ';
    }
    if (piece == 'K' && from == 4) {
        if (to == 6) { gBoard[5] = gBoard[7]; gBoard[7] = ' '; }
        else if (to == 2) { gBoard[3] = gBoard[0]; gBoard[0] = ' '; }
    }
    if (piece == 'k' && from == 60) {
        if (to == 62) { gBoard[61] = gBoard[63]; gBoard[63] = ' '; }
        else if (to == 58) { gBoard[59] = gBoard[56]; gBoard[56] = ' '; }
    }
    gBoard[to] = promo ? ((gSide == 0) ? (char)toupper(promo) : (char)tolower(promo)) : piece;
    gEp = -1;
    if (piece == 'P' && (to - from) == 16) gEp = from + 8;
    if (piece == 'p' && (from - to) == 16) gEp = from - 8;
    if (piece == 'K') gCastle &= ~3;
    if (piece == 'k') gCastle &= ~12;
    if (from == 0 || to == 0) gCastle &= ~2;
    if (from == 7 || to == 7) gCastle &= ~1;
    if (from == 56 || to == 56) gCastle &= ~8;
    if (from == 63 || to == 63) gCastle &= ~4;
    if (piece == 'P' || piece == 'p' || captured != ' ') gHalf = 0; else gHalf++;
    if (gSide == 1) gFull++;
    gSide = 1 - gSide;
}

static NSString *generateFEN(void) {
    NSMutableString *fen = [NSMutableString string];
    for (int rank = 7; rank >= 0; rank--) {
        int empty = 0;
        for (int file = 0; file < 8; file++) {
            char p = gBoard[rank * 8 + file];
            if (p == ' ') { empty++; }
            else {
                if (empty) { [fen appendFormat:@"%d", empty]; empty = 0; }
                [fen appendFormat:@"%c", p];
            }
        }
        if (empty) [fen appendFormat:@"%d", empty];
        if (rank > 0) [fen appendString:@"/"];
    }
    [fen appendFormat:@" %c ", gSide == 0 ? 'w' : 'b'];
    NSMutableString *cas = [NSMutableString string];
    if (gCastle & 1) [cas appendString:@"K"];
    if (gCastle & 2) [cas appendString:@"Q"];
    if (gCastle & 4) [cas appendString:@"k"];
    if (gCastle & 8) [cas appendString:@"q"];
    [fen appendString:cas.length ? cas : @"-"];
    if (gEp >= 0) [fen appendFormat:@" %c%c", 'a'+(gEp%8), '1'+(gEp/8)];
    else [fen appendString:@" -"];
    [fen appendFormat:@" %d %d", gHalf, gFull];
    return fen;
}

static NSString *TCN_TABLE = @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789!?{~}(^)[_]@#$,./`-*+=";

static int tcnIndex(unichar c) {
    NSUInteger idx = [TCN_TABLE rangeOfString:[NSString stringWithCharacters:&c length:1]].location;
    return (idx == NSNotFound) ? -1 : (int)idx;
}

__attribute__((unused))
static NSString *decodeTCNToFEN(NSString *initialFEN, NSString *encoded) {
    parseFEN(initialFEN);
    gPgnStartFen = [initialFEN copy];
    if (!gUciSeq) gUciSeq = [NSMutableString string];
    [gUciSeq setString:@""];
    if (!encoded.length) return generateFEN();
    for (NSUInteger i = 0; i + 1 < encoded.length; i += 2) {
        int fromIdx = tcnIndex([encoded characterAtIndex:i]);
        int toIdx   = tcnIndex([encoded characterAtIndex:i + 1]);
        if (fromIdx < 0 || fromIdx > 63 || toIdx < 0) continue;
        int from = fromIdx, to;
        char promo = 0;
        if (toIdx <= 63) {
            to = toIdx;
        } else {
            int offset = toIdx - 64;
            int pieceIdx = offset / 3;
            int dir = offset % 3;
            static const char promoChars[] = "qnrb";
            if (pieceIdx < 4) promo = promoChars[pieceIdx];
            int fromFile = from % 8;
            int toFile = fromFile + dir - 1;
            to = (from >= 48) ? (56 + toFile) : (0 + toFile);
        }
        applyMove(from, to, promo);
        char u[6] = { (char)('a' + from % 8), (char)('1' + from / 8),
                      (char)('a' + to % 8),   (char)('1' + to / 8),
                      (char)(promo ? tolower((unsigned char)promo) : 0), 0 };
        [gUciSeq appendFormat:@"%s ", u];
    }
    return generateFEN();
}

static NSMutableArray<CALayer *> *gArrowLayers = nil;
static __weak UIView *gBoardView = nil;
static __weak UIView *gBotBoard  = nil;
static __weak UIView *gDrawBoard = nil;
static NSArray *gCurrentArrows = nil;
static BOOL    gArrowFlipped = NO;

static CGPoint squareToPoint(int sq, CGRect bounds, BOOL flipped) {
    int file = sq % 8;
    int rank = sq / 8;
    CGFloat sqW = bounds.size.width / 8.0;
    CGFloat sqH = bounds.size.height / 8.0;
    CGFloat x = flipped ? (7 - file) * sqW + sqW / 2.0 : file * sqW + sqW / 2.0;
    CGFloat y = flipped ? rank * sqH + sqH / 2.0       : (7 - rank) * sqH + sqH / 2.0;
    return CGPointMake(x, y);
}

static BOOL parseMoveUCI(NSString *move, int *fromSq, int *toSq) {
    if (move.length < 4) return NO;
    int ff = [move characterAtIndex:0] - 'a';
    int fr = [move characterAtIndex:1] - '1';
    int tf = [move characterAtIndex:2] - 'a';
    int tr = [move characterAtIndex:3] - '1';
    if (ff < 0 || ff > 7 || fr < 0 || fr > 7 || tf < 0 || tf > 7 || tr < 0 || tr > 7) return NO;
    *fromSq = fr * 8 + ff;
    *toSq   = tr * 8 + tf;
    return YES;
}

static UIBezierPath *arrowPath(CGPoint from, CGPoint to, CGFloat headLen, CGFloat headW, CGFloat shaftW) {
    CGFloat dx = to.x - from.x, dy = to.y - from.y;
    CGFloat len = sqrtf(dx * dx + dy * dy);
    if (len < 1) return nil;
    CGFloat ux = dx / len, uy = dy / len;
    CGFloat px = -uy,      py = ux;
    UIBezierPath *path = [UIBezierPath bezierPath];
    [path moveToPoint:CGPointMake(from.x + px * shaftW / 2, from.y + py * shaftW / 2)];
    [path addLineToPoint:CGPointMake(to.x - ux * headLen + px * shaftW / 2, to.y - uy * headLen + py * shaftW / 2)];
    [path addLineToPoint:CGPointMake(to.x - ux * headLen + px * headW / 2,  to.y - uy * headLen + py * headW / 2)];
    [path addLineToPoint:to];
    [path addLineToPoint:CGPointMake(to.x - ux * headLen - px * headW / 2,  to.y - uy * headLen - py * headW / 2)];
    [path addLineToPoint:CGPointMake(to.x - ux * headLen - px * shaftW / 2, to.y - uy * headLen - py * shaftW / 2)];
    [path addLineToPoint:CGPointMake(from.x - px * shaftW / 2, from.y - py * shaftW / 2)];
    [path closePath];
    return path;
}

static void clearArrow(void) {
    for (CALayer *l in gArrowLayers) [l removeFromSuperlayer];
    [gArrowLayers removeAllObjects];
    gCurrentArrows = nil;
}

static CAShapeLayer *buildArrowLayer(NSString *moveUCI, CGRect bounds, BOOL flipped,
                                     double evalForUs, int rank) {
    int fromSq = 0, toSq = 0;
    if (!parseMoveUCI(moveUCI, &fromSq, &toSq) || bounds.size.width < 8) return nil;
    CGFloat sqSize = bounds.size.width / 8.0;
    UIBezierPath *path = arrowPath(squareToPoint(fromSq, bounds, flipped),
                                   squareToPoint(toSq,   bounds, flipped),
                                   sqSize * 0.45, sqSize * 0.65 * gArrowThick, sqSize * 0.25 * gArrowThick);
    if (!path) return nil;

    CGFloat a = gArrowAlpha;
    UIColor *fillColor, *strokeColor;
    if (rank > 0) {
        CGFloat sa = a * 0.55;
        fillColor   = [UIColor colorWithRed:0.55 green:0.55 blue:0.6 alpha:sa];
        strokeColor = [UIColor colorWithRed:0.35 green:0.35 blue:0.4 alpha:MIN(1.0, sa + 0.2)];
    } else if (!gArrowEvalColor || evalForUs > 1.0) {
        fillColor   = [UIColor colorWithRed:0.2 green:0.8 blue:0.2 alpha:a];
        strokeColor = [UIColor colorWithRed:0.1 green:0.5 blue:0.1 alpha:MIN(1.0, a + 0.2)];
    } else if (evalForUs < -1.0) {
        fillColor   = [UIColor colorWithRed:0.9 green:0.2 blue:0.2 alpha:a];
        strokeColor = [UIColor colorWithRed:0.6 green:0.1 blue:0.1 alpha:MIN(1.0, a + 0.2)];
    } else {
        fillColor   = [UIColor colorWithRed:0.95 green:0.75 blue:0.1 alpha:a];
        strokeColor = [UIColor colorWithRed:0.7  green:0.55 blue:0.0 alpha:MIN(1.0, a + 0.2)];
    }

    CAShapeLayer *layer = [CAShapeLayer layer];
    layer.path = path.CGPath;
    layer.fillColor = fillColor.CGColor;
    layer.strokeColor = strokeColor.CGColor;
    layer.lineWidth = 1.5;
    layer.zPosition = 9999 - rank;
    return layer;
}

static void drawArrowsCore(UIView *board, BOOL flipped) {
    if (!board || !board.window || !gCurrentArrows.count) return;
    CGRect bounds = board.bounds;
    CGFloat sqSize = bounds.size.width / 8.0;
    if (!gArrowLayers) gArrowLayers = [NSMutableArray array];
    for (CALayer *l in gArrowLayers) [l removeFromSuperlayer];
    [gArrowLayers removeAllObjects];

    for (NSDictionary *a in gCurrentArrows) {
        CAShapeLayer *layer = buildArrowLayer(a[@"move"], bounds, flipped,
                                              [a[@"eval"] doubleValue], [a[@"rank"] intValue]);
        if (layer) { [board.layer addSublayer:layer]; [gArrowLayers addObject:layer]; }

        NSString *label = a[@"label"];
        int fromSq = 0, toSq = 0;
        if (gShowEvalLabels && label.length && parseMoveUCI(a[@"move"], &fromSq, &toSq)) {
            CGPoint toPt = squareToPoint(toSq, bounds, flipped);
            CATextLayer *tl = [CATextLayer layer];
            tl.string = label;
            tl.fontSize = MAX(8.0, sqSize * 0.30);
            tl.alignmentMode = kCAAlignmentCenter;
            tl.foregroundColor = [UIColor whiteColor].CGColor;
            tl.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.6].CGColor;
            tl.cornerRadius = 3; tl.masksToBounds = YES;
            tl.contentsScale = [UIScreen mainScreen].scale;
            CGFloat lw = sqSize * 0.7, lh = sqSize * 0.36;
            tl.frame = CGRectMake(toPt.x - lw / 2, toPt.y - lh / 2, lw, lh);
            tl.zPosition = 10001;
            [board.layer addSublayer:tl]; [gArrowLayers addObject:tl];
        }
    }
}

static void drawArrowsOnBoard(NSArray *arrows, UIView *board, BOOL flipped) {
    dispatch_async(dispatch_get_main_queue(), ^{
        clearArrow();
        gCurrentArrows = [arrows copy];
        gArrowFlipped = flipped;
        drawArrowsCore(board, flipped);
    });
}

static void showSettingsMenu(void);

@interface CHAssistBtnHandler : NSObject
+ (void)floatBtnTapped;
+ (void)handlePan:(UIPanGestureRecognizer *)pan;
+ (void)handleLongPress:(UILongPressGestureRecognizer *)lp;
@end

@implementation CHAssistBtnHandler
+ (void)floatBtnTapped {
    if (gSkipNextTap) { gSkipNextTap = NO; return; }
    showSettingsMenu();
}
+ (void)handlePan:(UIPanGestureRecognizer *)pan {
    UIView *btn = pan.view;
    UIView *container = btn.superview;
    CGPoint t = [pan translationInView:container];
    btn.center = CGPointMake(btn.center.x + t.x, btn.center.y + t.y);
    [pan setTranslation:CGPointZero inView:container];
}
+ (void)handleLongPress:(UILongPressGestureRecognizer *)lp {
    if (lp.state != UIGestureRecognizerStateBegan) return;
    gSkipNextTap = YES;
    gEnabled = !gEnabled;
    savePrefs();
    if (!gEnabled) clearArrow();
    showQualityToast(gEnabled ? @"▶ Assistant On" : @"⏸ Assistant Paused",
                     gEnabled ? CH_ACCENT : [UIColor systemRedColor]);
}
@end

static UIWindow *gBtnWin = nil;
static UIButton *gFloatBtn = nil;

static UIWindowScene *currentActiveWindowScene(void) {
    if (@available(iOS 13, *)) {
        NSSet<UIScene *> *scenes = [UIApplication sharedApplication].connectedScenes;
        for (UIScene *sc in scenes) {
            if (sc.activationState == UISceneActivationStateForegroundActive &&
                [sc isKindOfClass:[UIWindowScene class]]) {
                return (UIWindowScene *)sc;
            }
        }
        for (UIScene *sc in scenes) {
            if ([sc isKindOfClass:[UIWindowScene class]]) return (UIWindowScene *)sc;
        }
    }
    return nil;
}

static void setupFloatingButton(void) {
    if (gBtnWin && gFloatBtn) {
        UIWindowScene *sc = currentActiveWindowScene();
        if (@available(iOS 13, *)) {
            if (sc && gBtnWin.windowScene != sc) gBtnWin.windowScene = sc;
        }
        gBtnWin.hidden = NO;
        [gBtnWin makeKeyAndVisible];
        return;
    }

    UIWindowScene *activeScene = currentActiveWindowScene();
    if (@available(iOS 13, *)) {
        if (activeScene) gBtnWin = [[UIWindow alloc] initWithWindowScene:activeScene];
    }
    if (!gBtnWin) gBtnWin = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];

    gBtnWin.windowLevel = UIWindowLevelAlert + 2;
    gBtnWin.backgroundColor = [UIColor clearColor];
    gBtnWin.userInteractionEnabled = YES;
    gBtnWin.rootViewController = [[UIViewController alloc] init];
    gBtnWin.rootViewController.view.backgroundColor = [UIColor clearColor];
    gBtnWin.rootViewController.view.userInteractionEnabled = YES;

    CGFloat btnSize = 40;
    CGFloat screenW = [UIScreen mainScreen].bounds.size.width;
    CGFloat screenH = [UIScreen mainScreen].bounds.size.height;

    gFloatBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    gFloatBtn.frame = CGRectMake(screenW - btnSize - 8, screenH * 0.45, btnSize, btnSize);
    gFloatBtn.backgroundColor = [UIColor colorWithRed:0.15 green:0.15 blue:0.15 alpha:0.85];
    gFloatBtn.layer.cornerRadius = 8;
    gFloatBtn.layer.borderColor = [UIColor colorWithWhite:0.4 alpha:1].CGColor;
    gFloatBtn.layer.borderWidth = 1;
    [gFloatBtn setTitle:@"♟" forState:UIControlStateNormal];
    gFloatBtn.titleLabel.font = [UIFont systemFontOfSize:20];
    [gFloatBtn addTarget:[CHAssistBtnHandler class] action:@selector(floatBtnTapped) forControlEvents:UIControlEventTouchUpInside];

    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:[CHAssistBtnHandler class] action:@selector(handlePan:)];
    [gFloatBtn addGestureRecognizer:pan];

    UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc]
        initWithTarget:[CHAssistBtnHandler class] action:@selector(handleLongPress:)];
    lp.minimumPressDuration = 0.45;
    [gFloatBtn addGestureRecognizer:lp];

    [gBtnWin.rootViewController.view addSubview:gFloatBtn];
    gBtnWin.hidden = NO;
    [gBtnWin makeKeyAndVisible];
    dbg(@"setupFloatingButton: created");
    [[UIApplication sharedApplication].delegate.window makeKeyWindow];
}

%hook UIWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (self == gBtnWin) {
        CGPoint btnPoint = [gFloatBtn convertPoint:point fromView:self.rootViewController.view];
        if ([gFloatBtn pointInside:btnPoint withEvent:event]) return gFloatBtn;
        return nil;
    }
    return %orig;
}
%end

static UIWindow *gMenuWin = nil;

static UIWindow *menuWin(void) {
    if (gMenuWin) return gMenuWin;
    UIWindowScene *sc = currentActiveWindowScene();
    if (@available(iOS 13, *)) {
        if (sc) gMenuWin = [[UIWindow alloc] initWithWindowScene:sc];
    }
    if (!gMenuWin) gMenuWin = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    gMenuWin.windowLevel = UIWindowLevelAlert + 3;
    gMenuWin.rootViewController = [[UIViewController alloc] init];
    gMenuWin.backgroundColor = [UIColor clearColor];
    gMenuWin.hidden = YES;
    return gMenuWin;
}

static void hideMenu(void) {
    gMenuWin.hidden = YES;
    [[UIApplication sharedApplication].delegate.window makeKeyWindow];
}

static void showAC(UIAlertController *ac) {
    UIWindow *w = menuWin();
    w.hidden = NO;
    [w makeKeyAndVisible];
    UIViewController *r = w.rootViewController;
    if (r.presentedViewController)
        [r dismissViewControllerAnimated:NO completion:^{ [r presentViewController:ac animated:YES completion:nil]; }];
    else [r presentViewController:ac animated:YES completion:nil];
}

__attribute__((unused))
static UIView *findBoardArea(UIView *view, int depth) {
    if (!view || depth > 25) return nil;
    CGFloat w = view.bounds.size.width, h = view.bounds.size.height;
    if (w > 200 && h > 200 && fabs(w - h) < w * 0.15 && !view.hidden && view.alpha > 0.1) return view;
    for (UIView *sub in view.subviews) {
        UIView *found = findBoardArea(sub, depth + 1);
        if (found) return found;
    }
    return nil;
}

static void showDebugLog(void) {
    NSString *logStr = gLog.count ? [gLog componentsJoinedByString:@"\n"] : @"No entries.";
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"Debug Log" message:logStr preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"📋 Copy Logs" style:UIAlertActionStyleDefault handler:^(UIAlertAction *_) {
        [UIPasteboard generalPasteboard].string = logStr; hideMenu();
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"Clear" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *_) {
        [gLog removeAllObjects]; hideMenu();
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"Close" style:UIAlertActionStyleCancel handler:^(UIAlertAction *_) { hideMenu(); }]];
    showAC(ac);
}

static void showCredits(void) {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"Chess Assistant"
        message:@"Made by @epicccccc\nSF18 + Auto Play by Yousseif" preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(UIAlertAction *_) { hideMenu(); }]];
    showAC(ac);
}

static void redrawArrows(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIView *b = gDrawBoard ?: gBoardView;
        if (b && b.window && gCurrentArrows.count) drawArrowsCore(b, gArrowFlipped);
    });
}

@interface CHSettingsPanel : UIView
+ (void)show;
@end

@implementation CHSettingsPanel
+ (void)show {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"Chess Assistant"
        message:[NSString stringWithFormat:@"ELO: %ld | %@", (long)gElo, gEnabled ? @"ON" : @"OFF"]
        preferredStyle:UIAlertControllerStyleActionSheet];
    [ac addAction:[UIAlertAction actionWithTitle:gEnabled ? @"Pause" : @"Enable" style:UIAlertActionStyleDefault handler:^(UIAlertAction *_) {
        gEnabled = !gEnabled; savePrefs(); if (!gEnabled) clearArrow(); hideMenu();
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"Debug Log" style:UIAlertActionStyleDefault handler:^(UIAlertAction *_) {
        hideMenu(); showDebugLog();
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"Credits" style:UIAlertActionStyleDefault handler:^(UIAlertAction *_) {
        hideMenu(); showCredits();
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"Close" style:UIAlertActionStyleCancel handler:^(UIAlertAction *_) { hideMenu(); }]];
    showAC(ac);
}
@end

static void showSettingsMenu(void) {
    dispatch_async(dispatch_get_main_queue(), ^{ [CHSettingsPanel show]; });
}

static void updateFloatBtn(NSString *text) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!gFloatBtn) return;
        [gFloatBtn setTitle:text forState:UIControlStateNormal];
        CGFloat w = (text.length > 2) ? 56 : 40;
        CGRect f = gFloatBtn.frame;
        gFloatBtn.frame = CGRectMake(f.origin.x, f.origin.y, w, 32);
        gFloatBtn.titleLabel.font = (text.length > 2) ? [UIFont boldSystemFontOfSize:13] : [UIFont systemFontOfSize:20];
    });
}

static void showQualityToast(NSString *text, UIColor *color) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!gFloatBtn || !gBtnWin) return;
        UILabel *toast = [[UILabel alloc] init];
        toast.text = text;
        toast.font = [UIFont boldSystemFontOfSize:13];
        toast.textColor = [UIColor whiteColor];
        toast.backgroundColor = [(color ?: [UIColor darkGrayColor]) colorWithAlphaComponent:0.92];
        toast.textAlignment = NSTextAlignmentCenter;
        toast.layer.cornerRadius = 9;
        toast.clipsToBounds = YES;
        [toast sizeToFit];
        CGFloat w = toast.bounds.size.width + 20, h = 24;
        CGPoint c = gFloatBtn.center;
        toast.frame = CGRectMake(c.x - w / 2, c.y - 40, w, h);
        [gBtnWin addSubview:toast];
        [UIView animateWithDuration:0.3 delay:1.6 options:0 animations:^{ toast.alpha = 0; } completion:^(BOOL f){ [toast removeFromSuperview]; }];
    });
}

static NSMutableArray *gEvalBarLayers = nil;
static void removeEvalBar(void) {
    for (CALayer *l in gEvalBarLayers) [l removeFromSuperlayer];
    [gEvalBarLayers removeAllObjects];
}
static void updateEvalBar(void) {
    removeEvalBar();
    UIView *board = gDrawBoard ?: gBoardView ?: gBotBoard;
    if (!gShowEvalBar || !gBarHave || !board || !board.window) return;
    CGFloat barH = 16;
    CGRect bF = board.bounds;
    if (bF.size.width < 60) return;
    CGRect bar = CGRectMake(2, board.layer.masksToBounds ? 3 : -(barH * 2 + 6), bF.size.width - 4, barH);
    double frac = gBarIsMate ? (gBarMateWhite > 0 ? 0.95 : 0.05) : MIN(0.97, MAX(0.03, evalToWinPct(gBarWhiteEval, NO, 0) / 100.0));
    if (!gEvalBarLayers) gEvalBarLayers = [NSMutableArray array];
    CALayer *bg = [CALayer layer]; bg.frame = bar; bg.backgroundColor = [UIColor colorWithWhite:0.13 alpha:0.94].CGColor; bg.cornerRadius = 4;
    CALayer *fill = [CALayer layer]; fill.frame = CGRectMake(1, 1, MAX(2, (bar.size.width - 2) * frac), barH - 2); fill.backgroundColor = [UIColor whiteColor].CGColor; fill.cornerRadius = 3;
    [board.layer addSublayer:bg]; [board.layer addSublayer:fill];
    [gEvalBarLayers addObjectsFromArray:@[bg, fill]];
}

__attribute__((unused))
static void setMyColor(NSInteger c, NSString *src) {
    if (gMyColor != c) dbg([NSString stringWithFormat:@"COLOR %ld -> %ld (%@)", (long)gMyColor, (long)c, src]);
    gMyColor = c;
}

__attribute__((unused))
static void dumpMoveSelectors(id obj, NSString *tag) {
    (void)obj; (void)tag;
}

static void ensureMaiaLoaded(void) {
    if (!MaiaAvailable()) MaiaLoadEmbedded();
}

static NSString *buildPGN(void) {
    return gUciSeq.length ? [NSString stringWithFormat:@"[Event \"Chess Assistant\"]\n\n%@\n*\n", gUciSeq] : nil;
}

static void applyEngineResult(NSString *bestmove, NSArray *extraMoves, BOOL isMate, int mateIn,
                              double rawEval, UIView *drawBoard) {
    double evalForUs = (gMyColor == 1) ? -rawEval : rawEval;
    if (isMate && gMyColor == 1) mateIn = -mateIn;
    gLastEval = isMate ? (mateIn > 0 ? 999 : -999) : evalForUs;
    gHasEval = YES;
    gBarWhiteEval = rawEval; gBarIsMate = isMate; gBarMateWhite = isMate ? ((gMyColor == 1) ? -mateIn : mateIn) : 0; gBarHave = YES;

    NSString *btnText = isMate ? [NSString stringWithFormat:@"M%d", abs(mateIn)]
                               : (gShowWinPct ? [NSString stringWithFormat:@"%.0f%%", evalToWinPct(evalForUs, NO, 0)]
                                              : [NSString stringWithFormat:@"%+.1f", evalForUs]);
    updateFloatBtn(btnText);

    UIView *board = drawBoard ?: gDrawBoard ?: gBoardView;
    if (board) {
        NSMutableArray *arrows = [NSMutableArray array];
        [arrows addObject:@{@"move": bestmove, @"eval": @(gLastEval), @"rank": @0, @"label": formatEvalLabel(evalForUs, isMate, mateIn)}];
        int rank = 1;
        for (NSDictionary *c in extraMoves) {
            if (rank >= gArrowCount) break;
            [arrows addObject:@{@"move": c[@"move"], @"eval": @(gLastEval), @"rank": @(rank), @"label": c[@"label"] ?: @""}];
            rank++;
        }
        drawArrowsOnBoard(arrows, board, gForcedFlip == 1);
        updateEvalBar();
    }
}

@interface CHAppDelegate : NSObject
- (void)applicationDidBecomeActive:(id)app;
@end

%hook CHAppDelegate
- (void)applicationDidBecomeActive:(id)app {
    %orig;
    loadPrefs();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        setupFloatingButton();
    });
}
%end

%ctor {
    gLoadTime = [NSDate date];
    loadPrefs();
    dbg(@"loaded v2.5.2 (SF18 + Maia3)");
    EngineStart();
    ensureMaiaLoaded();

    [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification
                                                      object:nil
                                                       queue:[NSOperationQueue mainQueue]
                                                  usingBlock:^(NSNotification *note) {
        setupFloatingButton();
    }];

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (!gBtnWin) {
            dbg(@"fallback: calling setupFloatingButton");
            setupFloatingButton();
        }
    });

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(6.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (!gBtnWin) {
            dbg(@"fallback2: retrying setupFloatingButton");
            setupFloatingButton();
        }
    });
}