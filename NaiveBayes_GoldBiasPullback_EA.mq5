//+------------------------------------------------------------------+
//| Naive Bayes Gold Bias Pullback EA v2.1                           |
//| 14-Feature ICT/SMC-Aware Probabilistic Trading System            |
//| Self-retraining on every new bar · Universal symbol support      |
//| ATR-adaptive SL/TP · Two-column dashboard                        |
//+------------------------------------------------------------------+
#property copyright   "NaiveBayes Gold Bias Pullback EA"
#property version     "2.10"
#property strict

#include <Trade\Trade.mqh>
#include <Trade\PositionInfo.mqh>

CTrade         trade;
CPositionInfo  posInfo;

//=====================================================================
//  CONSTANTS
//=====================================================================
#define NB_NUM_FEATURES   14
#define NB_MAX_BINS        4     // max bins any single feature uses
#define NB_NUM_CLASSES     3     // BUY, SELL, HOLD
#define NB_MAGIC       20260707
#define DASH_PREFIX    "NB_GBP_"

//=====================================================================
//  ENUMS
//=====================================================================
enum NB_Class    { NB_BUY=0, NB_SELL=1, NB_HOLD=2 };
enum SignalState { ST_WAITING=0, ST_PREP_BUY=1, ST_PREP_SELL=2,
                   ST_BUY_NOW=3, ST_SELL_NOW=4 };

//=====================================================================
//  INPUTS
//=====================================================================
input group "=== NAIVE BAYES ENGINE ==="
input int    LookbackCandles    = 500;    // Training history depth (bars)
input int    Lookahead          = 5;      // Predict N bars ahead
input int    RetrainEveryBars   = 1;      // Re-train every N new bars (1=each bar)
input double HighProbThreshold  = 65.0;   // Prob% for instant entry
input double MedProbThreshold   = 45.0;   // Prob% to arm PREPARING state

input group "=== RISK MANAGEMENT ==="
input double RiskPercent        = 2.0;    // Risk per trade as % of balance
input double ATR_SL_Mult        = 1.5;    // SL = ATR × this multiplier
input double RR_Ratio           = 1.8;    // TP = SL × RR ratio
input double MaxLotSize         = 0.50;   // Hard lot cap
input double MaxSpreadPips      = 3.0;    // Block entry above this spread
input double ATR_VolatilityGate = 3.0;    // Min ATR pips to allow trade (filters dead markets)

input group "=== SESSION TIMES (Server) ==="
input int    AsianStartHour     = 0;
input int    AsianEndHour       = 8;
input int    LondonStartHour    = 8;
input int    LondonEndHour      = 16;
input int    NewYorkStartHour   = 13;
input int    NewYorkEndHour     = 21;

input group "=== ICT / SMC FEATURE TOGGLES ==="
input bool   UseOB              = true;   // Order Blocks
input bool   UseFVG             = true;   // Fair Value Gaps
input bool   UseBOSCHoCH        = true;   // BOS / CHoCH structure
input bool   UseLiquiditySweep  = true;   // Liquidity sweep detection
input bool   UseCRT             = true;   // Candle Range Theory
input bool   UseSessionAMD      = true;   // Session highs/lows (AMD)
input bool   UseH4Bias          = true;   // H4/D1 macro trend bias
input bool   UseFibLevels       = true;   // Fibonacci retracement levels
input bool   UseMurrayLevels    = true;   // Murray Math channel levels
input bool   UsePsychLevels     = true;   // Gold psychological levels
input bool   UsePivots          = true;   // Daily/Weekly pivots

input group "=== ORDER BLOCKS ==="
input int    OBScanBars         = 60;     // H1 bars to scan for OBs
input double OBMinBodyPips      = 8.0;    // Min OB candle body (pips)

input group "=== FAIR VALUE GAPS ==="
input double FVGMinGapPips      = 5.0;    // Min gap size (pips) — smaller for M15
input int    FVGExpiryHours     = 48;     // Hours before FVG expires

input group "=== HEIKEN ASHI CONFIRMATION ==="
input double HA_WickTolerancePct = 0.10;  // Wick tolerance as % of ATR (for metals)

input group "=== OVERTRADING PROTECTION ==="
input int    MaxDailyTrades     = 8;      // Max trades per day (0=unlimited)
input double MaxDailyLossUSD    = 10.0;   // Stop trading after daily loss exceeds (0=off)

input group "=== GOLD BIAS / PULLBACK TRACKER ==="
input double BiasBaseLot             = 0.01;   // Normalize gold move value to this lot size
input double BiasConfirmUSD          = 30.0;   // Direction is confirmed after this move from day open
input double BiasOpenRetestUSD       = 2.0;    // Near day open after confirmation = danger zone
input double PullbackSafeMinUSD      = 20.0;   // Safer pullback lower band
input double PullbackSafeMaxUSD      = 30.0;   // Safer pullback upper band
input double PullbackCautionMinUSD   = 15.0;   // Early/caution pullback lower band
input double PullbackCautionMaxUSD   = 18.0;   // Early/caution pullback upper band
input bool   RequirePullbackConfirm  = true;   // HA / MA / RSI should agree before SAFE label
input double ZoneRejectMinUSD        = 10.0;   // Min rejection from a point of interest
input double ZoneRejectStrongUSD     = 20.0;   // Strong rejection marker
input double ZoneTouchToleranceUSD   = 3.0;    // Price tolerance for retouching a zone
input int    ZoneRetouchWarnMinutes  = 120;    // Repeated touches in this window warn of breakout
input int    MaxInterestZones        = 8;      // Dashboard zones to show
input bool   MurrayUseTodayRange     = true;   // Use today's M15 range for intraday Murray
input int    MurrayLookbackBars      = 96;     // M15 fallback bars when not using today range
input double MurrayNearUSD           = 6.0;    // Near-level alert distance per base lot
input double PsychNearUSD            = 8.0;    // Near psychological level per base lot
input double PsychHundredSize        = 100.0;  // Gold psychological round-number band
input double PsychMaxStopUSD         = 50.0;   // Max suggested SL distance per base lot
input bool   PsychRequireRealizedSUP = true;   // New-band buys need a printed support
input bool   CRTRespectInterestZones = true;   // Block CRT signals into proven rejection zones

input group "=== DASHBOARD POSITION ==="
input int    DashboardCorner    = 0;
input int    DashboardX         = 10;
input int    DashboardY         = 20;

//=====================================================================
//  INDICATOR HANDLES
//=====================================================================
int h_RSI          = INVALID_HANDLE;
int h_MAFast       = INVALID_HANDLE;   // SMA 10
int h_MASlow       = INVALID_HANDLE;   // SMA 30
int h_ATR14        = INVALID_HANDLE;   // ATR 14 on M15
int h_ATR14_H1     = INVALID_HANDLE;   // ATR 14 on H1
int h_EMA200_D1    = INVALID_HANDLE;   // EMA 200 on D1

//=====================================================================
//  NAIVE BAYES MODEL
//=====================================================================
int    g_FeatureBins[NB_NUM_FEATURES];   // bins per feature
double g_Prior[NB_NUM_CLASSES];
// likelihood[class][feature][bin]
double g_Likelihood[NB_NUM_CLASSES][NB_NUM_FEATURES][NB_MAX_BINS];
int    g_TrainFeatures[];   // flat: [sample * NB_NUM_FEATURES + feat]
int    g_TrainLabels[];
int    g_SampleCount = 0;
double g_ClassProbs[NB_NUM_CLASSES];     // last prediction raw probs
double g_Confidence  = 0;               // confidence %
int    g_Prediction  = NB_HOLD;

//=====================================================================
//  SIGNAL STATE
//=====================================================================
SignalState g_SignalState = ST_WAITING;
string      g_SignalLabel = "WAITING";
int         g_PrepBarCount = 0;          // bars since PREPARING armed
datetime    g_LastBarTime  = 0;          // track new bars
int         g_BarsSinceRetrain = 0;

//=====================================================================
//  ICT GLOBALS — Order Blocks
//=====================================================================
struct OBZone {
   double   high;
   double   low;
   datetime created;
   bool     mitigated;
};
OBZone g_BullOBs[];   int g_BullOBCount = 0;
OBZone g_BearOBs[];   int g_BearOBCount = 0;
double g_BullOB_High = 0, g_BullOB_Low = 0;
double g_BearOB_High = 0, g_BearOB_Low = 0;
bool   g_NearBullOB = false, g_NearBearOB = false;

//=====================================================================
//  ICT GLOBALS — Fair Value Gaps
//=====================================================================
struct FVGZone {
   double   high;
   double   low;
   int      dir;       // 1=bull, -1=bear
   datetime created;
   bool     filled;
};
FVGZone g_FVGs[];      int g_FVGCount = 0;
bool   g_NearBullFVG = false, g_NearBearFVG = false;
double g_NearestFVGHigh = 0, g_NearestFVGLow = 0;
int    g_NearestFVGDir = 0;

//=====================================================================
//  ICT GLOBALS — Structure (BOS / CHoCH)
//=====================================================================
string   g_StructureLabel = "RANGING";
bool     g_BOS   = false;
bool     g_CHoCH = false;
int      g_CHoCHDir = 0;   // 1=bull reversal, -1=bear reversal
double   g_SwingHigh1 = 0, g_SwingHigh2 = 0;
double   g_SwingLow1  = 0, g_SwingLow2  = 0;
datetime g_BOSTime   = 0;
datetime g_CHoCHTime = 0;
bool     g_BOSActive   = false;
bool     g_CHoCHActive = false;
int      g_BOSPersistBars = 12;  // h1 bars persistence

//=====================================================================
//  ICT GLOBALS — Liquidity Sweep
//=====================================================================
bool   g_LiquiditySweep = false;
string g_SweepLevel = "";
int    g_SweepDir = 0;   // 1=bull sweep (expect up), -1=bear

//=====================================================================
//  ICT GLOBALS — CRT (Candle Range Theory)
//=====================================================================
bool   g_CRT_Bull  = false;
bool   g_CRT_Bear  = false;
double g_CRT_Level = 0;
bool   g_CRT_Blocked = false;
string g_CRT_BlockReason = "";

//=====================================================================
//  ICT GLOBALS — Session AMD
//=====================================================================
double g_AsianHigh = 0, g_AsianLow = 99999;
double g_LondonHigh = 0, g_LondonLow = 99999;
double g_NYHigh = 0, g_NYLow = 99999;
double g_AsianOpen = 0, g_LondonOpen = 0, g_NYOpen = 0;
int    g_AsianBias = 0, g_LondonBias = 0, g_NYBias = 0; // 1=stretched up, -1=stretched down, 0=balanced/pending
double g_PrevDayHigh = 0, g_PrevDayLow = 0;
string g_Session = "OFF";

//=====================================================================
//  ICT GLOBALS — Macro Bias (H4/D1)
//=====================================================================
int    g_H4Bias = 0;   // -1 bear, 0 neutral, 1 bull
int    g_D1Bias = 0;

//=====================================================================
//  ICT GLOBALS — Fibonacci
//=====================================================================
double g_FibOriginHigh = 0, g_FibOriginLow = 0;
double g_Fib382 = 0, g_Fib50 = 0, g_Fib618 = 0;
bool   g_NearFib50 = false, g_NearFib618 = false;

//=====================================================================
//  MURRAY / PSYCHOLOGICAL LEVELS
//=====================================================================
double g_MurrayLevels[9];
bool   g_MurrayValid = false;
int    g_NearMurrayIndex = -1;
double g_NearMurrayDistUSD = 0;
string g_MurrayBiasNote = "Murray: n/a";
string g_MurrayEntryNote = "Entry map: n/a";
double g_PsychBandLow = 0, g_PsychBandHigh = 0;
double g_PsychSupport = 0, g_PsychResistance = 0;
double g_PsychStop1 = 0, g_PsychStop2 = 0, g_PsychStop3 = 0, g_PsychStopHard = 0;
string g_PsychNote = "Psych: n/a";
string g_PsychStopNote = "Stops: n/a";
string g_PsychLadderNote = "Ladder: n/a";
string g_PsychPrevNextNote = "Bands: n/a";

//=====================================================================
//  ICT GLOBALS — Pivots
//=====================================================================
double g_PP = 0, g_S1 = 0, g_R1 = 0, g_S2 = 0, g_R2 = 0;
double g_WPP = 0, g_WS1 = 0, g_WR1 = 0;

//=====================================================================
//  MARKET DATA
//=====================================================================
double g_ATR          = 0;       // current M15 ATR value (price units)
double g_ATR_H1       = 0;       // H1 ATR
double g_ATRPips      = 0;       // ATR in pips
double g_VolRatio     = 0;       // tick volume vs 50-bar avg
string g_VolumeState  = "NORMAL";
double g_RSI          = 50;
double g_MAFast       = 0;
double g_MASlow       = 0;
double g_VolatilityMult = 1.0;   // symbol-specific scale factor
double g_PipFactor    = 0;       // _Point * (5-digit ? 10 : 1)

//=====================================================================
//  GOLD BIAS / PULLBACK TRACKING
//=====================================================================
datetime g_BiasDayTime = 0;
double   g_BiasDayOpen = 0;
double   g_BiasDayHigh = 0;
double   g_BiasDayLow  = 0;
int      g_GoldBiasDir = 0;          // 1=bull, -1=bear, 0=unconfirmed
bool     g_BiasConfirmed = false;
bool     g_BiasDangerChange = false;
bool     g_BiasChanged = false;
int      g_BiasChangeCount = 0;
double   g_BiasMoveUSD = 0;
double   g_BiasFurthestPrice = 0;
double   g_BiasFurthestUSD = 0;
double   g_PullbackUSD = 0;
string   g_BiasLabel = "UNCONFIRMED";
string   g_BiasChangeLabel = "WAITING";
string   g_PullbackLabel = "WAIT";
bool     g_PullbackConfirmed = false;

struct InterestZone {
   double   price;
   int      type;          // 1=support bounce, -1=resistance rejection
   double   rejectUSD;
   int      touches;
   int      recentTouches;
   datetime lastTouch;
   bool     breakWarning;
};
InterestZone g_InterestZones[];
int          g_InterestZoneCount = 0;

//=====================================================================
//  TRADE TRACKING
//=====================================================================
bool   g_TradeOpen    = false;
int    g_TradeDir     = 0;       // 1=buy, -1=sell
double g_TradeEntry   = 0;
double g_TradeSL      = 0;
double g_TradeTP      = 0;
double g_TradeLot     = 0;
double g_TradePnL     = 0;
int    g_TradeBarCount = 0;
double g_SL_USD       = 0;      // SL in account currency (for dashboard)
double g_TP_USD       = 0;

int    g_DailyTrades  = 0;
int    g_DailyWins    = 0;
int    g_DailyLosses  = 0;
double g_DailyPnL     = 0;
double g_DailyMaxLoss = 0;
int    g_LastTradeDay  = -1;

// Last 5 signals log
struct SignalLog {
   string dir;
   string timeStr;
   double prob;
   string result;
   double pnl;
};
SignalLog g_SignalHistory[5];
int       g_SignalHistCount = 0;

//=====================================================================
//  HEIKEN ASHI STATE
//=====================================================================
double g_HA_Open = 0, g_HA_Close = 0, g_HA_High = 0, g_HA_Low = 0;
bool   g_HA_Bullish = false, g_HA_Bearish = false;
bool   g_HA_Topless = false;   // no upper wick → strong bull
bool   g_HA_Bottomless = false; // no lower wick → strong bear

//++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++
//  SECTION 1: UTILITY FUNCTIONS
//++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++

//+------------------------------------------------------------------+
//| Detect symbol characteristics for universal support              |
//+------------------------------------------------------------------+
void DetectSymbolProfile()
{
   string sym = _Symbol;
   g_VolatilityMult = 1.0;

   // Determine pip factor (5-digit vs 3-digit brokers)
   int digits = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   if(digits == 5 || digits == 3)
      g_PipFactor = _Point * 10.0;
   else if(digits == 2)     // JPY pairs or Gold with 2 digits
      g_PipFactor = _Point * 10.0;
   else if(digits == 1)     // Silver, some metals
      g_PipFactor = _Point * 10.0;
   else
      g_PipFactor = _Point * 10.0;

   // Gold / Silver
   if(StringFind(sym, "XAU") >= 0 || StringFind(sym, "GOLD") >= 0)
      g_VolatilityMult = 2.0;
   else if(StringFind(sym, "XAG") >= 0 || StringFind(sym, "SILVER") >= 0)
      g_VolatilityMult = 1.8;
   // GBP volatility premium
   else if(StringFind(sym, "GBP") >= 0)
      g_VolatilityMult = 1.3;
   // JPY pairs — pip factor different
   else if(StringFind(sym, "JPY") >= 0)
      g_VolatilityMult = 1.1;
   // Indices
   else if(StringFind(sym, "US30") >= 0 || StringFind(sym, "NAS") >= 0 ||
           StringFind(sym, "SPX") >= 0 || StringFind(sym, "DAX") >= 0)
      g_VolatilityMult = 2.5;
}

//+------------------------------------------------------------------+
//| Get current session name                                         |
//+------------------------------------------------------------------+
string GetSession()
{
   MqlDateTime dt;
   TimeToStruct(TimeCurrent(), dt);
   int h = dt.hour;
   if(h >= AsianStartHour   && h < AsianEndHour)   { g_Session = "ASIAN";    return g_Session; }
   if(h >= LondonStartHour  && h < LondonEndHour)  { g_Session = "LONDON";   return g_Session; }
   if(h >= NewYorkStartHour && h < NewYorkEndHour)  { g_Session = "NEW YORK"; return g_Session; }
   g_Session = "OFF-HOURS";
   return g_Session;
}

//+------------------------------------------------------------------+
//| Session bin for NB feature (0=Asian,1=London,2=NY,3=Off)         |
//+------------------------------------------------------------------+
int GetSessionBin()
{
   MqlDateTime dt;
   TimeToStruct(TimeCurrent(), dt);
   int h = dt.hour;
   if(h >= AsianStartHour   && h < AsianEndHour)   return 0;
   if(h >= LondonStartHour  && h < LondonEndHour)  return 1;
   if(h >= NewYorkStartHour && h < NewYorkEndHour)  return 2;
   return 3;
}

//+------------------------------------------------------------------+
//| Session bin for a historical bar time                            |
//+------------------------------------------------------------------+
int GetSessionBinAt(datetime t)
{
   MqlDateTime dt;
   TimeToStruct(t, dt);
   int h = dt.hour;
   if(h >= AsianStartHour   && h < AsianEndHour)   return 0;
   if(h >= LondonStartHour  && h < LondonEndHour)  return 1;
   if(h >= NewYorkStartHour && h < NewYorkEndHour)  return 2;
   return 3;
}

//+------------------------------------------------------------------+
//| Convert USD amount to price distance for the current symbol      |
//+------------------------------------------------------------------+
double USDtoPriceDist(double usdAmount, double lot)
{
   double tickVal  = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE);
   double tickSize = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   if(tickVal <= 0 || tickSize <= 0 || lot <= 0) {
      double pipValue = 10.0 * lot;
      double pips = usdAmount / pipValue;
      return pips * g_PipFactor;
   }
   double pricePerUSD = tickSize / (tickVal * lot);
   return usdAmount * pricePerUSD;
}

//+------------------------------------------------------------------+
//| Convert price distance to pips                                   |
//+------------------------------------------------------------------+
double PriceToPips(double dist)
{
   if(g_PipFactor <= 0) return 0;
   return dist / g_PipFactor;
}

//+------------------------------------------------------------------+
//| Convert price distance to account-currency value at base lot     |
//+------------------------------------------------------------------+
double PriceDistToBaseLotUSD(double dist)
{
   double tickVal  = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE);
   double tickSize = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   if(tickVal <= 0 || tickSize <= 0 || BiasBaseLot <= 0)
      return 0;

   return MathAbs(dist) / tickSize * tickVal * BiasBaseLot;
}

//+------------------------------------------------------------------+
//| Basic continuation confirmation for pullback entries             |
//+------------------------------------------------------------------+
bool HasPullbackConfirmation(int dir)
{
   if(dir > 0)
      return (g_HA_Bullish || g_MAFast > g_MASlow || g_RSI > 50.0);
   if(dir < 0)
      return (g_HA_Bearish || g_MAFast < g_MASlow || g_RSI < 50.0);
   return false;
}

//+------------------------------------------------------------------+
//| Reset daily gold bias tracker                                    |
//+------------------------------------------------------------------+
void ResetGoldBiasTracker(datetime dayTime, double dayOpen)
{
   g_BiasDayTime = dayTime;
   g_BiasDayOpen = dayOpen;
   g_BiasDayHigh = dayOpen;
   g_BiasDayLow = dayOpen;
   g_GoldBiasDir = 0;
   g_BiasConfirmed = false;
   g_BiasDangerChange = false;
   g_BiasChanged = false;
   g_BiasChangeCount = 0;
   g_BiasMoveUSD = 0;
   g_BiasFurthestPrice = dayOpen;
   g_BiasFurthestUSD = 0;
   g_PullbackUSD = 0;
   g_BiasLabel = "UNCONFIRMED";
   g_BiasChangeLabel = "WAITING";
   g_PullbackLabel = "WAIT";
   g_PullbackConfirmed = false;
}

//+------------------------------------------------------------------+
//| Track daily gold direction bias and pullback quality             |
//+------------------------------------------------------------------+
void UpdateGoldBiasPullback()
{
   datetime dayTime = iTime(_Symbol, PERIOD_D1, 0);
   double dayOpen = iOpen(_Symbol, PERIOD_D1, 0);
   if(dayTime == 0 || dayOpen <= 0)
      return;

   if(g_BiasDayTime != dayTime)
      ResetGoldBiasTracker(dayTime, dayOpen);

   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double price = (bid > 0 && ask > 0) ? (bid + ask) * 0.5 : iClose(_Symbol, PERIOD_CURRENT, 0);
   if(price <= 0)
      return;

   double confirmDist = USDtoPriceDist(BiasConfirmUSD, BiasBaseLot);
   double openRetestDist = USDtoPriceDist(BiasOpenRetestUSD, BiasBaseLot);
   if(confirmDist <= 0)
      return;

   MqlRates rates[];
   int copied = CopyRates(_Symbol, PERIOD_M15, dayTime, TimeCurrent(), rates);
   if(copied <= 0)
      return;

   g_BiasDayHigh = dayOpen;
   g_BiasDayLow = dayOpen;
   g_GoldBiasDir = 0;
   g_BiasConfirmed = false;
   g_BiasDangerChange = false;
   g_BiasChanged = false;
   g_BiasChangeCount = 0;
   g_BiasFurthestPrice = dayOpen;

   for(int i = 0; i < copied; i++) {
      double barHigh = MathMax(rates[i].high, dayOpen);
      double barLow = MathMin(rates[i].low, dayOpen);
      g_BiasDayHigh = MathMax(g_BiasDayHigh, rates[i].high);
      g_BiasDayLow = MathMin(g_BiasDayLow, rates[i].low);

      double upMove = barHigh - dayOpen;
      double downMove = dayOpen - barLow;

      if(!g_BiasConfirmed) {
         bool bullHit = (upMove >= confirmDist);
         bool bearHit = (downMove >= confirmDist);

         if(bullHit || bearHit) {
            if(bullHit && bearHit) {
               g_GoldBiasDir = (rates[i].close >= dayOpen) ? 1 : -1;
               if(MathAbs(upMove - downMove) > _Point)
                  g_GoldBiasDir = (upMove > downMove) ? 1 : -1;
            } else {
               g_GoldBiasDir = bullHit ? 1 : -1;
            }

            g_BiasConfirmed = true;
            g_BiasFurthestPrice = (g_GoldBiasDir > 0) ? barHigh : barLow;
         }
      } else {
         if(g_GoldBiasDir > 0) {
            g_BiasFurthestPrice = MathMax(g_BiasFurthestPrice, rates[i].high);

            if(rates[i].low <= dayOpen + openRetestDist)
               g_BiasDangerChange = true;

            if(g_BiasDangerChange && rates[i].low < dayOpen) {
               g_GoldBiasDir = -1;
               g_BiasChanged = true;
               g_BiasChangeCount++;
               g_BiasDangerChange = false;
               g_BiasFurthestPrice = rates[i].low;
            }
         } else if(g_GoldBiasDir < 0) {
            g_BiasFurthestPrice = MathMin(g_BiasFurthestPrice, rates[i].low);

            if(rates[i].high >= dayOpen - openRetestDist)
               g_BiasDangerChange = true;

            if(g_BiasDangerChange && rates[i].high > dayOpen) {
               g_GoldBiasDir = 1;
               g_BiasChanged = true;
               g_BiasChangeCount++;
               g_BiasDangerChange = false;
               g_BiasFurthestPrice = rates[i].high;
            }
         }
      }
   }

   g_BiasDayHigh = MathMax(g_BiasDayHigh, price);
   g_BiasDayLow = MathMin(g_BiasDayLow, price);

   if(g_BiasConfirmed) {
      if(g_GoldBiasDir > 0)
         g_BiasFurthestPrice = MathMax(g_BiasFurthestPrice, price);
      else if(g_GoldBiasDir < 0)
         g_BiasFurthestPrice = MathMin(g_BiasFurthestPrice, price);
   }

   double signedMove = price - g_BiasDayOpen;
   g_BiasMoveUSD = PriceDistToBaseLotUSD(signedMove);

   g_BiasFurthestUSD = PriceDistToBaseLotUSD(g_BiasFurthestPrice - g_BiasDayOpen);
   if(g_GoldBiasDir > 0)
      g_PullbackUSD = PriceDistToBaseLotUSD(g_BiasFurthestPrice - price);
   else if(g_GoldBiasDir < 0)
      g_PullbackUSD = PriceDistToBaseLotUSD(price - g_BiasFurthestPrice);
   else
      g_PullbackUSD = 0;

   g_PullbackConfirmed = HasPullbackConfirmation(g_GoldBiasDir);

   if(!g_BiasConfirmed)
      g_BiasLabel = "UNCONFIRMED";
   else if(g_GoldBiasDir > 0)
      g_BiasLabel = "BULLISH";
   else if(g_GoldBiasDir < 0)
      g_BiasLabel = "BEARISH";

   if(g_BiasChanged)
      g_BiasChangeLabel = "BIAS CHANGE x" + IntegerToString(g_BiasChangeCount);
   else if(g_BiasDangerChange)
      g_BiasChangeLabel = "DANGER: OPEN RETEST";
   else
      g_BiasChangeLabel = "STABLE";

   if(!g_BiasConfirmed) {
      g_PullbackLabel = "WAIT BIAS";
   } else if(g_PullbackUSD >= PullbackSafeMinUSD && g_PullbackUSD <= PullbackSafeMaxUSD) {
      g_PullbackLabel = (!RequirePullbackConfirm || g_PullbackConfirmed) ? "SAFE ENTRY" : "WAIT CONFIRM";
   } else if(g_PullbackUSD >= PullbackCautionMinUSD && g_PullbackUSD <= PullbackCautionMaxUSD) {
      g_PullbackLabel = "CAUTION EARLY";
   } else if(g_PullbackUSD > PullbackSafeMaxUSD) {
      g_PullbackLabel = "DEEP PULLBACK";
   } else {
      g_PullbackLabel = "WAIT";
   }
}

//+------------------------------------------------------------------+
//| Reset rejection / bounce interest zones                          |
//+------------------------------------------------------------------+
void ResetInterestZones()
{
   int cap = MathMax(MaxInterestZones * 3, 8);
   ArrayResize(g_InterestZones, cap);
   g_InterestZoneCount = 0;
}

//+------------------------------------------------------------------+
//| Add or merge a rejection zone                                    |
//+------------------------------------------------------------------+
void AddInterestZone(double price, int type, double rejectUSD,
                     datetime touchTime, double tolerance)
{
   int cap = ArraySize(g_InterestZones);
   if(cap <= 0) {
      ArrayResize(g_InterestZones, MathMax(MaxInterestZones * 3, 8));
      cap = ArraySize(g_InterestZones);
   }

   for(int i = 0; i < g_InterestZoneCount; i++) {
      if(g_InterestZones[i].type == type &&
         MathAbs(g_InterestZones[i].price - price) <= tolerance) {
         int oldTouches = MathMax(g_InterestZones[i].touches, 1);
         g_InterestZones[i].price = (g_InterestZones[i].price * oldTouches + price) / (oldTouches + 1);
         g_InterestZones[i].rejectUSD = MathMax(g_InterestZones[i].rejectUSD, rejectUSD);
         g_InterestZones[i].touches++;
         if(touchTime > g_InterestZones[i].lastTouch)
            g_InterestZones[i].lastTouch = touchTime;
         return;
      }
   }

   int slot = g_InterestZoneCount;
   if(slot >= cap) {
      slot = 0;
      for(int i = 1; i < cap; i++) {
         if(g_InterestZones[i].rejectUSD < g_InterestZones[slot].rejectUSD)
            slot = i;
      }
   } else {
      g_InterestZoneCount++;
   }

   g_InterestZones[slot].price = price;
   g_InterestZones[slot].type = type;
   g_InterestZones[slot].rejectUSD = rejectUSD;
   g_InterestZones[slot].touches = 1;
   g_InterestZones[slot].recentTouches = 0;
   g_InterestZones[slot].lastTouch = touchTime;
   g_InterestZones[slot].breakWarning = false;
}

//+------------------------------------------------------------------+
//| Detect support/resistance bounce zones from today's price action |
//+------------------------------------------------------------------+
void UpdateInterestZones()
{
   ResetInterestZones();

   datetime dayTime = iTime(_Symbol, PERIOD_D1, 0);
   if(dayTime == 0)
      return;

   MqlRates rates[];
   int copied = CopyRates(_Symbol, PERIOD_M15, dayTime, TimeCurrent(), rates);
   if(copied < 3)
      return;

   double rejectDist = USDtoPriceDist(ZoneRejectMinUSD, BiasBaseLot);
   double touchTol = USDtoPriceDist(ZoneTouchToleranceUSD, BiasBaseLot);
   if(rejectDist <= 0 || touchTol <= 0)
      return;

   int lookaheadBars = MathMax(1, ZoneRetouchWarnMinutes / 15);

   for(int i = 0; i < copied - 1; i++) {
      int end = MathMin(copied - 1, i + lookaheadBars);

      double maxHighAfter = rates[i + 1].high;
      double minLowAfter = rates[i + 1].low;
      for(int j = i + 1; j <= end; j++) {
         maxHighAfter = MathMax(maxHighAfter, rates[j].high);
         minLowAfter = MathMin(minLowAfter, rates[j].low);
      }

      double supportReject = PriceDistToBaseLotUSD(maxHighAfter - rates[i].low);
      if(maxHighAfter - rates[i].low >= rejectDist)
         AddInterestZone(rates[i].low, 1, supportReject, rates[i].time, touchTol);

      double resistanceReject = PriceDistToBaseLotUSD(rates[i].high - minLowAfter);
      if(rates[i].high - minLowAfter >= rejectDist)
         AddInterestZone(rates[i].high, -1, resistanceReject, rates[i].time, touchTol);
   }

   datetime warnFrom = TimeCurrent() - ZoneRetouchWarnMinutes * 60;
   for(int z = 0; z < g_InterestZoneCount; z++) {
      g_InterestZones[z].recentTouches = 0;
      g_InterestZones[z].breakWarning = false;

      for(int i = 0; i < copied; i++) {
         if(rates[i].time < warnFrom)
            continue;

         bool touched = (rates[i].low <= g_InterestZones[z].price + touchTol &&
                         rates[i].high >= g_InterestZones[z].price - touchTol);
         if(touched)
            g_InterestZones[z].recentTouches++;
      }

      g_InterestZones[z].breakWarning = (g_InterestZones[z].recentTouches >= 2);
   }
}

//+------------------------------------------------------------------+
//| Dashboard text for rejection / bounce zones                      |
//+------------------------------------------------------------------+
string InterestZoneText(int idx)
{
   if(idx < 0 || idx >= g_InterestZoneCount)
      return "";

   string typ = (g_InterestZones[idx].type > 0) ? "SUP" : "RES";
   string strength = (g_InterestZones[idx].rejectUSD >= ZoneRejectStrongUSD) ? " STRONG" : "";
   string warn = g_InterestZones[idx].breakWarning ? " WARN" : "";

   return "  " + typ + " " + DoubleToString(g_InterestZones[idx].price, _Digits) +
          " rej $" + DoubleToString(g_InterestZones[idx].rejectUSD, 0) +
          " t" + IntegerToString(g_InterestZones[idx].touches) +
          strength + warn;
}

//+------------------------------------------------------------------+
//| Find nearest realised SUP / RES around a reference price         |
//+------------------------------------------------------------------+
bool FindRealizedZone(int type, bool belowRef, double refPrice,
                      double maxDist, double &zonePrice)
{
   bool found = false;
   double bestDist = DBL_MAX;

   for(int i = 0; i < g_InterestZoneCount; i++) {
      if(g_InterestZones[i].type != type)
         continue;

      bool proven = (g_InterestZones[i].rejectUSD >= ZoneRejectMinUSD ||
                     g_InterestZones[i].touches >= 1);
      if(!proven)
         continue;

      if(belowRef && g_InterestZones[i].price >= refPrice)
         continue;
      if(!belowRef && g_InterestZones[i].price <= refPrice)
         continue;

      double dist = MathAbs(refPrice - g_InterestZones[i].price);
      if(maxDist > 0 && dist > maxDist)
         continue;

      if(dist < bestDist) {
         bestDist = dist;
         zonePrice = g_InterestZones[i].price;
         found = true;
      }
   }

   return found;
}

//+------------------------------------------------------------------+
//| Find nearest 10-dollar psych step around a reference price       |
//+------------------------------------------------------------------+
double PsychStepAround(double refPrice, bool belowRef)
{
   if(PsychHundredSize <= 0)
      return 0;

   double bandLow = MathFloor(refPrice / PsychHundredSize) * PsychHundredSize;
   double step = PsychHundredSize / 10.0;

   if(belowRef) {
      double lvl = MathFloor((refPrice - bandLow) / step) * step + bandLow;
      if(lvl >= refPrice)
         lvl -= step;
      return lvl;
   }

   double lvl = MathCeil((refPrice - bandLow) / step) * step + bandLow;
   if(lvl <= refPrice)
      lvl += step;
   return lvl;
}

//+------------------------------------------------------------------+
//| Append a compact price to a dashboard list                       |
//+------------------------------------------------------------------+
void AppendPrice(string &text, double price)
{
   if(price <= 0)
      return;
   if(text != "")
      text += "/";
   text += DoubleToString(price, _Digits);
}

//+------------------------------------------------------------------+
//| Block CRT when it points directly into a proven opposite zone    |
//+------------------------------------------------------------------+
bool IsCRTBlockedByInterestZone(int crtDir, double level, string &reason)
{
   reason = "";
   if(!CRTRespectInterestZones || crtDir == 0 || level <= 0)
      return false;

   double touchTol = USDtoPriceDist(ZoneTouchToleranceUSD, BiasBaseLot);
   if(touchTol <= 0)
      touchTol = 3.0 * g_PipFactor;

   for(int i = 0; i < g_InterestZoneCount; i++) {
      bool oppositeZone = (crtDir > 0 && g_InterestZones[i].type < 0) ||
                          (crtDir < 0 && g_InterestZones[i].type > 0);
      if(!oppositeZone)
         continue;

      if(MathAbs(level - g_InterestZones[i].price) > touchTol)
         continue;

      bool provenZone = (g_InterestZones[i].rejectUSD >= ZoneRejectStrongUSD ||
                         g_InterestZones[i].touches >= 2 ||
                         g_InterestZones[i].breakWarning);
      if(!provenZone)
         continue;

      reason = (g_InterestZones[i].type < 0 ? "RES " : "SUP ") +
               DoubleToString(g_InterestZones[i].price, _Digits) +
               " t" + IntegerToString(g_InterestZones[i].touches);
      if(g_InterestZones[i].breakWarning)
         reason += " WARN";
      return true;
   }

   return false;
}

//++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++
//  SECTION 2: INDICATOR REFRESH
//++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++

//+------------------------------------------------------------------+
//| Refresh all indicator values from handles                        |
//+------------------------------------------------------------------+
void RefreshIndicators()
{
   double buf[1];

   // RSI
   if(h_RSI != INVALID_HANDLE && CopyBuffer(h_RSI, 0, 0, 1, buf) == 1)
      g_RSI = buf[0];

   // MA Fast / Slow
   if(h_MAFast != INVALID_HANDLE && CopyBuffer(h_MAFast, 0, 0, 1, buf) == 1)
      g_MAFast = buf[0];
   if(h_MASlow != INVALID_HANDLE && CopyBuffer(h_MASlow, 0, 0, 1, buf) == 1)
      g_MASlow = buf[0];

   // ATR M15
   if(h_ATR14 != INVALID_HANDLE && CopyBuffer(h_ATR14, 0, 0, 1, buf) == 1) {
      g_ATR = buf[0];
      g_ATRPips = PriceToPips(g_ATR);
   }

   // ATR H1
   if(h_ATR14_H1 != INVALID_HANDLE && CopyBuffer(h_ATR14_H1, 0, 0, 1, buf) == 1)
      g_ATR_H1 = buf[0];

   // Tick volume ratio (current vs 50-bar average)
   long volBuf[51];
   if(CopyTickVolume(_Symbol, PERIOD_M15, 0, 51, volBuf) == 51) {
      long sum = 0;
      for(int i = 1; i <= 50; i++) sum += volBuf[i];
      double avg = (double)sum / 50.0;
      g_VolRatio = (avg > 0) ? (double)volBuf[0] / avg : 1.0;
      g_VolumeState = (g_VolRatio >= 2.0) ? "HIGH" :
                      (g_VolRatio >= 1.3) ? "ABOVE_AVG" :
                      (g_VolRatio <= 0.5) ? "LOW" : "NORMAL";
   }
}

//+------------------------------------------------------------------+
//| Compute Heiken Ashi from raw OHLC                                |
//+------------------------------------------------------------------+
void ComputeHeikenAshi()
{
   double o1 = iOpen (_Symbol, PERIOD_M15, 1);
   double h1 = iHigh (_Symbol, PERIOD_M15, 1);
   double l1 = iLow  (_Symbol, PERIOD_M15, 1);
   double c1 = iClose(_Symbol, PERIOD_M15, 1);

   double o0 = iOpen (_Symbol, PERIOD_M15, 0);
   double h0 = iHigh (_Symbol, PERIOD_M15, 0);
   double l0 = iLow  (_Symbol, PERIOD_M15, 0);
   double c0 = iClose(_Symbol, PERIOD_M15, 0);

   // Previous bar HA
   double prevHA_C = (o1 + h1 + l1 + c1) / 4.0;
   // Use raw open avg as seed for prev HA_Open (simplified 2-bar seed)
   double o2 = iOpen (_Symbol, PERIOD_M15, 2);
   double c2 = iClose(_Symbol, PERIOD_M15, 2);
   double prevHA_O = (o2 + c2) / 2.0;

   // Current bar HA
   g_HA_Close = (o0 + h0 + l0 + c0) / 4.0;
   g_HA_Open  = (prevHA_O + prevHA_C) / 2.0;
   g_HA_High  = MathMax(h0, MathMax(g_HA_Open, g_HA_Close));
   g_HA_Low   = MathMin(l0, MathMin(g_HA_Open, g_HA_Close));

   double wickTol = g_ATR * HA_WickTolerancePct;

   g_HA_Bullish = (g_HA_Close > g_HA_Open + _Point);
   g_HA_Bearish = (g_HA_Close < g_HA_Open - _Point);

   // Topless = high is very close to close (no/tiny upper wick) → strong bull
   g_HA_Topless   = g_HA_Bullish && (g_HA_High - g_HA_Close) <= wickTol;
   // Bottomless = low is very close to close (no lower wick) → strong bear
   g_HA_Bottomless = g_HA_Bearish && (g_HA_Close - g_HA_Low) <= wickTol;
}

//++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++
//  SECTION 3: ICT / SMC DETECTION FUNCTIONS
//++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++

//+------------------------------------------------------------------+
//| 3a. Detect Order Blocks (H1 timeframe)                           |
//+------------------------------------------------------------------+
void DetectOrderBlocks()
{
   if(!UseOB) return;

   double lastClose = iClose(_Symbol, PERIOD_H1, 1);

   // Step 1: mitigate existing OBs
   for(int b = 0; b < g_BullOBCount; b++) {
      if(!g_BullOBs[b].mitigated && lastClose < g_BullOBs[b].low)
         g_BullOBs[b].mitigated = true;
   }
   for(int b = 0; b < g_BearOBCount; b++) {
      if(!g_BearOBs[b].mitigated && lastClose > g_BearOBs[b].high)
         g_BearOBs[b].mitigated = true;
   }

   // Compress mitigated
   int w = 0;
   for(int b = 0; b < g_BullOBCount; b++)
      if(!g_BullOBs[b].mitigated) { if(w != b) g_BullOBs[w] = g_BullOBs[b]; w++; }
   g_BullOBCount = w;
   w = 0;
   for(int b = 0; b < g_BearOBCount; b++)
      if(!g_BearOBs[b].mitigated) { if(w != b) g_BearOBs[w] = g_BearOBs[b]; w++; }
   g_BearOBCount = w;

   // Step 2: scan for new OBs
   int    scanBars   = OBScanBars;
   int    impulseLen = 3;
   double minImpulse = 12.0;
   double minBody    = OBMinBodyPips * g_PipFactor;

   // Bullish OBs (demand)
   for(int i = impulseLen; i < scanBars && g_BullOBCount < 3; i++) {
      bool allBull = true;
      for(int j = 0; j < impulseLen; j++) {
         int idx = i - j;
         if(idx < 1) { allBull = false; break; }
         if(iClose(_Symbol, PERIOD_H1, idx) <= iOpen(_Symbol, PERIOD_H1, idx))
            { allBull = false; break; }
      }
      if(!allBull) continue;
      double impO = iOpen (_Symbol, PERIOD_H1, i);
      double impC = iClose(_Symbol, PERIOD_H1, i - impulseLen + 1);
      if(PriceToPips(impC - impO) < minImpulse) continue;

      int ob = i + 1;
      if(ob >= scanBars) continue;
      double obO = iOpen (_Symbol, PERIOD_H1, ob);
      double obC = iClose(_Symbol, PERIOD_H1, ob);
      if(obC >= obO) continue;
      if((obO - obC) < minBody) continue;

      datetime obTime = iTime(_Symbol, PERIOD_H1, ob);
      bool exists = false;
      for(int b = 0; b < g_BullOBCount; b++)
         if(g_BullOBs[b].created == obTime) { exists = true; break; }
      if(exists) continue;

      if(g_BullOBCount >= ArraySize(g_BullOBs))
         ArrayResize(g_BullOBs, g_BullOBCount + 4);
      g_BullOBs[g_BullOBCount].high      = obO;
      g_BullOBs[g_BullOBCount].low       = obC;
      g_BullOBs[g_BullOBCount].created   = obTime;
      g_BullOBs[g_BullOBCount].mitigated = false;
      g_BullOBCount++;
   }

   // Bearish OBs (supply)
   for(int i = impulseLen; i < scanBars && g_BearOBCount < 3; i++) {
      bool allBear = true;
      for(int j = 0; j < impulseLen; j++) {
         int idx = i - j;
         if(idx < 1) { allBear = false; break; }
         if(iClose(_Symbol, PERIOD_H1, idx) >= iOpen(_Symbol, PERIOD_H1, idx))
            { allBear = false; break; }
      }
      if(!allBear) continue;
      double impO = iOpen (_Symbol, PERIOD_H1, i);
      double impC = iClose(_Symbol, PERIOD_H1, i - impulseLen + 1);
      if(PriceToPips(impO - impC) < minImpulse) continue;

      int ob = i + 1;
      if(ob >= scanBars) continue;
      double obO = iOpen (_Symbol, PERIOD_H1, ob);
      double obC = iClose(_Symbol, PERIOD_H1, ob);
      if(obC <= obO) continue;
      if((obC - obO) < minBody) continue;

      datetime obTime = iTime(_Symbol, PERIOD_H1, ob);
      bool exists = false;
      for(int b = 0; b < g_BearOBCount; b++)
         if(g_BearOBs[b].created == obTime) { exists = true; break; }
      if(exists) continue;

      if(g_BearOBCount >= ArraySize(g_BearOBs))
         ArrayResize(g_BearOBs, g_BearOBCount + 4);
      g_BearOBs[g_BearOBCount].high      = obC;
      g_BearOBs[g_BearOBCount].low       = obO;
      g_BearOBs[g_BearOBCount].created   = obTime;
      g_BearOBs[g_BearOBCount].mitigated = false;
      g_BearOBCount++;
   }

   // Step 3: find nearest OB to price
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   g_BullOB_High = 0; g_BullOB_Low = 0;
   g_BearOB_High = 0; g_BearOB_Low = 0;
   g_NearBullOB = false; g_NearBearOB = false;
   double proxDist = 5.0 * g_PipFactor;

   double bestBD = 99999, bestSD = 99999;
   for(int b = 0; b < g_BullOBCount; b++) {
      double mid = (g_BullOBs[b].high + g_BullOBs[b].low) / 2.0;
      double dist = MathAbs(bid - mid);
      if(dist < bestBD) {
         bestBD = dist;
         g_BullOB_High = g_BullOBs[b].high;
         g_BullOB_Low  = g_BullOBs[b].low;
      }
      if(bid >= g_BullOBs[b].low - proxDist && bid <= g_BullOBs[b].high + proxDist)
         g_NearBullOB = true;
   }
   for(int b = 0; b < g_BearOBCount; b++) {
      double mid = (g_BearOBs[b].high + g_BearOBs[b].low) / 2.0;
      double dist = MathAbs(bid - mid);
      if(dist < bestSD) {
         bestSD = dist;
         g_BearOB_High = g_BearOBs[b].high;
         g_BearOB_Low  = g_BearOBs[b].low;
      }
      if(bid >= g_BearOBs[b].low - proxDist && bid <= g_BearOBs[b].high + proxDist)
         g_NearBearOB = true;
   }
}

//+------------------------------------------------------------------+
//| 3b. Detect Fair Value Gaps                                       |
//+------------------------------------------------------------------+
bool FVGExists(double high, double low, int dir)
{
   double tol = 1.0 * g_PipFactor;
   for(int f = 0; f < g_FVGCount; f++) {
      if(g_FVGs[f].dir == dir &&
         MathAbs(g_FVGs[f].high - high) < tol &&
         MathAbs(g_FVGs[f].low  - low)  < tol)
         return true;
   }
   return false;
}

void AddFVG(double high, double low, int dir, datetime created)
{
   if(g_FVGCount >= ArraySize(g_FVGs))
      ArrayResize(g_FVGs, g_FVGCount + 10);
   g_FVGs[g_FVGCount].high    = high;
   g_FVGs[g_FVGCount].low     = low;
   g_FVGs[g_FVGCount].dir     = dir;
   g_FVGs[g_FVGCount].created = created;
   g_FVGs[g_FVGCount].filled  = false;
   g_FVGCount++;
}

void DetectFairValueGaps()
{
   if(!UseFVG) return;

   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);

   // Mark filled via CE (Consequent Encroachment = 50% midpoint)
   for(int f = 0; f < g_FVGCount; f++) {
      if(g_FVGs[f].filled) continue;
      double ce = (g_FVGs[f].high + g_FVGs[f].low) / 2.0;
      if(g_FVGs[f].dir == 1 && bid <= ce) g_FVGs[f].filled = true;
      if(g_FVGs[f].dir == -1 && bid >= ce) g_FVGs[f].filled = true;
      if(TimeCurrent() - g_FVGs[f].created > FVGExpiryHours * 3600)
         g_FVGs[f].filled = true;
   }

   // Scan M15 bars for new FVGs
   int scanBars = 100;
   double minGap = FVGMinGapPips * g_PipFactor;

   double fvgH[], fvgL[];
   datetime fvgT[];
   ArraySetAsSeries(fvgH, true);
   ArraySetAsSeries(fvgL, true);
   ArraySetAsSeries(fvgT, true);
   int copyN = scanBars + 2;
   if(CopyHigh(_Symbol, PERIOD_M15, 0, copyN, fvgH) < copyN) return;
   if(CopyLow (_Symbol, PERIOD_M15, 0, copyN, fvgL) < copyN) return;
   if(CopyTime(_Symbol, PERIOD_M15, 0, copyN, fvgT) < copyN) return;

   for(int i = 2; i < scanBars; i++) {
      double b1H = fvgH[i + 1], b1L = fvgL[i + 1];
      double b3H = fvgH[i - 1], b3L = fvgL[i - 1];

      // Bull FVG: bar3 low > bar1 high (gap = unfilled demand)
      if(b3L > b1H + minGap) {
         if(!FVGExists(b3L, b1H, 1))
            AddFVG(b3L, b1H, 1, fvgT[i]);
      }
      // Bear FVG: bar3 high < bar1 low (gap = unfilled supply)
      if(b3H < b1L - minGap) {
         if(!FVGExists(b1L, b3H, -1))
            AddFVG(b1L, b3H, -1, fvgT[i]);
      }
   }

   // Compress filled
   int wr = 0;
   for(int f = 0; f < g_FVGCount; f++) {
      if(!g_FVGs[f].filled) { if(wr != f) g_FVGs[wr] = g_FVGs[f]; wr++; }
   }
   g_FVGCount = wr;

   // Find nearest FVG
   g_NearBullFVG = false; g_NearBearFVG = false;
   g_NearestFVGHigh = 0; g_NearestFVGLow = 0; g_NearestFVGDir = 0;
   double nearDist = 99999;
   double proxP = 5.0 * g_PipFactor;

   for(int f = 0; f < g_FVGCount; f++) {
      double mid = (g_FVGs[f].high + g_FVGs[f].low) / 2.0;
      double dist = MathAbs(bid - mid);
      bool inside = (bid >= g_FVGs[f].low - proxP && bid <= g_FVGs[f].high + proxP);
      if(inside && dist < nearDist) {
         nearDist = dist;
         g_NearestFVGHigh = g_FVGs[f].high;
         g_NearestFVGLow  = g_FVGs[f].low;
         g_NearestFVGDir  = g_FVGs[f].dir;
         if(g_FVGs[f].dir == 1)  g_NearBullFVG = true;
         if(g_FVGs[f].dir == -1) g_NearBearFVG = true;
      }
   }
}

//+------------------------------------------------------------------+
//| 3c. Detect Swing Structure (BOS / CHoCH) on H1                  |
//+------------------------------------------------------------------+
void DetectSwingStructure()
{
   if(!UseBOSCHoCH) return;

   int lookback = 3;
   int scanBars = 50;

   double swH[];
   double swL[];
   ArrayResize(swH, 6);
   ArrayResize(swL, 6);
   int shCnt = 0, slCnt = 0;

   for(int i = lookback; i < scanBars - lookback && (shCnt < 4 || slCnt < 4); i++) {
      double h = iHigh(_Symbol, PERIOD_H1, i);
      double l = iLow (_Symbol, PERIOD_H1, i);

      bool isSH = true;
      for(int j = 1; j <= lookback; j++) {
         if(iHigh(_Symbol, PERIOD_H1, i - j) >= h ||
            iHigh(_Symbol, PERIOD_H1, i + j) >= h) { isSH = false; break; }
      }
      if(isSH && shCnt < 4) swH[shCnt++] = h;

      bool isSL = true;
      for(int j = 1; j <= lookback; j++) {
         if(iLow(_Symbol, PERIOD_H1, i - j) <= l ||
            iLow(_Symbol, PERIOD_H1, i + j) <= l) { isSL = false; break; }
      }
      if(isSL && slCnt < 4) swL[slCnt++] = l;
   }

   g_SwingHigh1 = (shCnt >= 1) ? swH[0] : 0;
   g_SwingHigh2 = (shCnt >= 2) ? swH[1] : 0;
   g_SwingLow1  = (slCnt >= 1) ? swL[0] : 0;
   g_SwingLow2  = (slCnt >= 2) ? swL[1] : 0;

   string prevStruct = g_StructureLabel;

   // Persistence decay
   datetime h1Bar = iTime(_Symbol, PERIOD_H1, 0);
   if(g_BOSTime > 0 && h1Bar - g_BOSTime > g_BOSPersistBars * PeriodSeconds(PERIOD_H1))
      g_BOSActive = false;
   if(g_CHoCHTime > 0 && h1Bar - g_CHoCHTime > g_BOSPersistBars * PeriodSeconds(PERIOD_H1)) {
      g_CHoCHActive = false;
      g_CHoCHDir = 0;
   }

   bool freshBOS = false, freshCHoCH = false;

   if(shCnt >= 2 && slCnt >= 2) {
      double tol = _Point * 20;
      bool HH = (g_SwingHigh1 > g_SwingHigh2 + tol);
      bool HL = (g_SwingLow1  > g_SwingLow2  + tol);
      bool LH = (g_SwingHigh1 < g_SwingHigh2 - tol);
      bool LL = (g_SwingLow1  < g_SwingLow2  - tol);

      if(HH && HL)       g_StructureLabel = "BULLISH";
      else if(LH && LL)  g_StructureLabel = "BEARISH";
      else                g_StructureLabel = "RANGING";

      double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);

      if(g_StructureLabel == "BULLISH" && bid > g_SwingHigh1) freshBOS = true;
      if(g_StructureLabel == "BEARISH" && bid < g_SwingLow1)  freshBOS = true;

      if(prevStruct == "BULLISH"  && g_StructureLabel == "BEARISH") { freshCHoCH = true; g_CHoCHDir = -1; }
      if(prevStruct == "BEARISH"  && g_StructureLabel == "BULLISH") { freshCHoCH = true; g_CHoCHDir =  1; }

      if(prevStruct == "BEARISH" && shCnt >= 1 && bid > g_SwingHigh1)
         { freshCHoCH = true; g_CHoCHDir = 1; }
      if(prevStruct == "BULLISH" && slCnt >= 1 && bid < g_SwingLow1)
         { freshCHoCH = true; g_CHoCHDir = -1; }
   }

   if(freshBOS)   { g_BOSTime = h1Bar;   g_BOSActive = true; }
   if(freshCHoCH) { g_CHoCHTime = h1Bar;  g_CHoCHActive = true; }

   g_BOS   = g_BOSActive;
   g_CHoCH = g_CHoCHActive;
}

//+------------------------------------------------------------------+
//| 3d. Detect Liquidity Sweeps on M15                               |
//+------------------------------------------------------------------+
void DetectLiquiditySweep()
{
   if(!UseLiquiditySweep) return;

   g_LiquiditySweep = false;
   g_SweepLevel = "";
   g_SweepDir = 0;

   double barH = iHigh (_Symbol, PERIOD_M15, 1);
   double barL = iLow  (_Symbol, PERIOD_M15, 1);
   double barC = iClose(_Symbol, PERIOD_M15, 1);
   double tol  = 2.0 * g_PipFactor;

   // Low levels (buy-side liquidity)
   double loLvl[]; string loNm[];
   int loCnt = 0;
   ArrayResize(loLvl, 8); ArrayResize(loNm, 8);
   if(g_AsianLow  < 99999 && g_AsianLow > 0)  { loLvl[loCnt] = g_AsianLow;   loNm[loCnt] = "Asian Lo";   loCnt++; }
   if(g_LondonLow < 99999 && g_LondonLow > 0)  { loLvl[loCnt] = g_LondonLow;  loNm[loCnt] = "London Lo";  loCnt++; }
   if(g_NYLow     < 99999 && g_NYLow > 0)      { loLvl[loCnt] = g_NYLow;      loNm[loCnt] = "NY Lo";      loCnt++; }
   if(g_PrevDayLow > 0)  { loLvl[loCnt] = g_PrevDayLow; loNm[loCnt] = "PrevDay Lo"; loCnt++; }
   if(g_SwingLow1  > 0)  { loLvl[loCnt] = g_SwingLow1;  loNm[loCnt] = "Swing Lo";   loCnt++; }

   // High levels (sell-side liquidity)
   double hiLvl[]; string hiNm[];
   int hiCnt = 0;
   ArrayResize(hiLvl, 8); ArrayResize(hiNm, 8);
   if(g_AsianHigh > 0)   { hiLvl[hiCnt] = g_AsianHigh;   hiNm[hiCnt] = "Asian Hi";   hiCnt++; }
   if(g_LondonHigh > 0)  { hiLvl[hiCnt] = g_LondonHigh;  hiNm[hiCnt] = "London Hi";  hiCnt++; }
   if(g_NYHigh > 0)      { hiLvl[hiCnt] = g_NYHigh;      hiNm[hiCnt] = "NY Hi";      hiCnt++; }
   if(g_PrevDayHigh > 0) { hiLvl[hiCnt] = g_PrevDayHigh; hiNm[hiCnt] = "PrevDay Hi"; hiCnt++; }
   if(g_SwingHigh1 > 0)  { hiLvl[hiCnt] = g_SwingHigh1;  hiNm[hiCnt] = "Swing Hi";   hiCnt++; }

   // Bull sweep: dip below low, close above → expect UP
   for(int i = 0; i < loCnt; i++) {
      if(barL < loLvl[i] - tol && barC > loLvl[i]) {
         g_LiquiditySweep = true;
         g_SweepLevel = loNm[i];
         g_SweepDir = 1;
         return;
      }
   }
   // Bear sweep: spike above high, close below → expect DOWN
   for(int i = 0; i < hiCnt; i++) {
      if(barH > hiLvl[i] + tol && barC < hiLvl[i]) {
         g_LiquiditySweep = true;
         g_SweepLevel = hiNm[i];
         g_SweepDir = -1;
         return;
      }
   }
}

//+------------------------------------------------------------------+
//| 3e. CRT — Candle Range Theory (M15)                              |
//| Consequent Encroachment of prior candle's wick midpoint          |
//+------------------------------------------------------------------+
void DetectCRT()
{
   if(!UseCRT) return;

   g_CRT_Bull = false;
   g_CRT_Bear = false;
   g_CRT_Level = 0;
   g_CRT_Blocked = false;
   g_CRT_BlockReason = "";

   double o1 = iOpen (_Symbol, PERIOD_M15, 1);
   double h1 = iHigh (_Symbol, PERIOD_M15, 1);
   double l1 = iLow  (_Symbol, PERIOD_M15, 1);
   double c1 = iClose(_Symbol, PERIOD_M15, 1);

   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double tol = 2.0 * g_PipFactor;

   // Prior candle body extremes
   double bodyHi = MathMax(o1, c1);
   double bodyLo = MathMin(o1, c1);

   // Lower wick = l1 to bodyLo; upper wick = bodyHi to h1
   double lowerWickMid = (l1 + bodyLo) / 2.0;
   double upperWickMid = (h1 + bodyHi) / 2.0;
   double lowerWickLen = bodyLo - l1;
   double upperWickLen = h1 - bodyHi;

   // Bull CRT: prior candle left a lower wick, current price retests its midpoint
   if(lowerWickLen > tol) {
      if(MathAbs(bid - lowerWickMid) <= tol && bid > lowerWickMid) {
         g_CRT_Bull = true;
         g_CRT_Level = lowerWickMid;
      }
   }

   // Bear CRT: prior candle left an upper wick, current price retests its midpoint
   if(upperWickLen > tol) {
      if(MathAbs(bid - upperWickMid) <= tol && bid < upperWickMid) {
         g_CRT_Bear = true;
         g_CRT_Level = upperWickMid;
      }
   }

   string blockReason = "";
   if(g_CRT_Bull && IsCRTBlockedByInterestZone(1, g_CRT_Level, blockReason)) {
      g_CRT_Bull = false;
      g_CRT_Blocked = true;
      g_CRT_BlockReason = "bull into " + blockReason;
   }

   if(g_CRT_Bear && IsCRTBlockedByInterestZone(-1, g_CRT_Level, blockReason)) {
      g_CRT_Bear = false;
      g_CRT_Blocked = true;
      g_CRT_BlockReason = "bear into " + blockReason;
   }
}

//+------------------------------------------------------------------+
//| 3f. Session Highs/Lows (AMD tracking)                            |
//+------------------------------------------------------------------+
void AddSessionBar(double barOpen, double barHigh, double barLow,
                   double &sessOpen, double &sessHigh, double &sessLow)
{
   if(sessOpen <= 0) {
      sessOpen = barOpen;
      sessHigh = barHigh;
      sessLow = barLow;
      return;
   }

   sessHigh = MathMax(sessHigh, barHigh);
   sessLow = MathMin(sessLow, barLow);
}

//+------------------------------------------------------------------+
//| Bias from the furthest stretch away from a session open          |
//+------------------------------------------------------------------+
int SessionStretchBias(double sessOpen, double sessHigh, double sessLow)
{
   if(sessOpen <= 0 || sessHigh <= 0 || sessLow >= 99999)
      return 0;

   double stretchUp = sessHigh - sessOpen;
   double stretchDown = sessOpen - sessLow;
   double tol = MathMax(_Point * 2.0, g_PipFactor * 0.1);

   if(stretchUp > stretchDown + tol)
      return 1;
   if(stretchDown > stretchUp + tol)
      return -1;
   return 0;
}

//+------------------------------------------------------------------+
//| True when an hour belongs to a server-time session window        |
//+------------------------------------------------------------------+
bool HourInSession(int hour, int startHour, int endHour)
{
   if(startHour == endHour)
      return true;
   if(startHour < endHour)
      return (hour >= startHour && hour < endHour);
   return (hour >= startHour || hour < endHour);
}

//+------------------------------------------------------------------+
//| Format session dashboard line                                    |
//+------------------------------------------------------------------+
string SessionDashText(string name, double sessOpen, double sessHigh, double sessLow,
                       int bias, int startHour)
{
   if(sessOpen <= 0)
      return "  " + name + " : pending @" + IntegerToString(startHour) + ":00";

   string biasTxt = (bias > 0) ? "UP" : (bias < 0) ? "DOWN" : "BAL";
   return "  " + name + " O:" + DoubleToString(sessOpen, _Digits) +
          " H:" + DoubleToString(sessHigh, _Digits) +
          " L:" + DoubleToString(sessLow, _Digits) +
          " " + biasTxt;
}

void UpdateSessionLevels()
{
   if(!UseSessionAMD) return;

   g_AsianOpen = 0;  g_AsianHigh = 0;  g_AsianLow = 99999;  g_AsianBias = 0;
   g_LondonOpen = 0; g_LondonHigh = 0; g_LondonLow = 99999; g_LondonBias = 0;
   g_NYOpen = 0;     g_NYHigh = 0;     g_NYLow = 99999;     g_NYBias = 0;

   datetime dayTime = iTime(_Symbol, PERIOD_D1, 0);
   if(dayTime > 0) {
      MqlRates rates[];
      int copied = CopyRates(_Symbol, PERIOD_M15, dayTime, TimeCurrent(), rates);

      for(int i = 0; i < copied; i++) {
         MqlDateTime barDt;
         TimeToStruct(rates[i].time, barDt);
         int h = barDt.hour;

         if(HourInSession(h, AsianStartHour, AsianEndHour))
            AddSessionBar(rates[i].open, rates[i].high, rates[i].low,
                          g_AsianOpen, g_AsianHigh, g_AsianLow);

         if(HourInSession(h, LondonStartHour, LondonEndHour))
            AddSessionBar(rates[i].open, rates[i].high, rates[i].low,
                          g_LondonOpen, g_LondonHigh, g_LondonLow);

         if(HourInSession(h, NewYorkStartHour, NewYorkEndHour))
            AddSessionBar(rates[i].open, rates[i].high, rates[i].low,
                          g_NYOpen, g_NYHigh, g_NYLow);
      }
   }

   g_AsianBias = SessionStretchBias(g_AsianOpen, g_AsianHigh, g_AsianLow);
   g_LondonBias = SessionStretchBias(g_LondonOpen, g_LondonHigh, g_LondonLow);
   g_NYBias = SessionStretchBias(g_NYOpen, g_NYHigh, g_NYLow);

   // Previous day H/L from D1
   g_PrevDayHigh = iHigh(_Symbol, PERIOD_D1, 1);
   g_PrevDayLow  = iLow (_Symbol, PERIOD_D1, 1);
}

//+------------------------------------------------------------------+
//| 3g. Macro Bias — H4 structure + D1 EMA200                        |
//+------------------------------------------------------------------+
void DetectMacroBias()
{
   if(!UseH4Bias) return;

   // H4 swing structure (simplified: 3-bar swing detection)
   double h4SH1 = 0, h4SH2 = 0, h4SL1 = 0, h4SL2 = 0;
   int shC = 0, slC = 0;
   for(int i = 2; i < 30 && (shC < 2 || slC < 2); i++) {
      double hv = iHigh(_Symbol, PERIOD_H4, i);
      double lv = iLow (_Symbol, PERIOD_H4, i);
      bool isSH = (hv > iHigh(_Symbol, PERIOD_H4, i-1) && hv > iHigh(_Symbol, PERIOD_H4, i+1));
      bool isSL = (lv < iLow (_Symbol, PERIOD_H4, i-1) && lv < iLow (_Symbol, PERIOD_H4, i+1));
      if(isSH && shC < 2) { if(shC==0) h4SH1 = hv; else h4SH2 = hv; shC++; }
      if(isSL && slC < 2) { if(slC==0) h4SL1 = lv; else h4SL2 = lv; slC++; }
   }

   if(shC >= 2 && slC >= 2) {
      if(h4SH1 > h4SH2 && h4SL1 > h4SL2)      g_H4Bias =  1;
      else if(h4SH1 < h4SH2 && h4SL1 < h4SL2)  g_H4Bias = -1;
      else                                        g_H4Bias =  0;
   } else {
      g_H4Bias = 0;
   }

   // D1 EMA200 bias
   double buf[1];
   if(h_EMA200_D1 != INVALID_HANDLE && CopyBuffer(h_EMA200_D1, 0, 0, 1, buf) == 1) {
      double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
      if(bid > buf[0] + 5 * g_PipFactor)       g_D1Bias =  1;
      else if(bid < buf[0] - 5 * g_PipFactor)  g_D1Bias = -1;
      else                                       g_D1Bias =  0;
   }
}

//+------------------------------------------------------------------+
//| 3h. Fibonacci Levels from H1 swing                               |
//+------------------------------------------------------------------+
void CalcFibLevels()
{
   if(!UseFibLevels) return;

   if(g_SwingHigh1 <= 0 || g_SwingLow1 <= 0) return;

   g_FibOriginHigh = g_SwingHigh1;
   g_FibOriginLow  = g_SwingLow1;
   double range = g_FibOriginHigh - g_FibOriginLow;

   // If structure is bearish, fibs are measured from high downward (retracement up)
   // If bullish, fibs from low upward (retracement down)
   if(g_StructureLabel == "BEARISH" || g_H4Bias == -1) {
      // Bearish: retracement goes UP from low
      g_Fib382 = g_FibOriginLow + range * 0.382;
      g_Fib50  = g_FibOriginLow + range * 0.5;
      g_Fib618 = g_FibOriginLow + range * 0.618;
   } else {
      // Bullish: retracement goes DOWN from high
      g_Fib382 = g_FibOriginHigh - range * 0.382;
      g_Fib50  = g_FibOriginHigh - range * 0.5;
      g_Fib618 = g_FibOriginHigh - range * 0.618;
   }

   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double fibProx = 3.0 * g_PipFactor;
   g_NearFib50  = (MathAbs(bid - g_Fib50)  <= fibProx);
   g_NearFib618 = (MathAbs(bid - g_Fib618) <= fibProx);
}

//+------------------------------------------------------------------+
//| Murray Math channel levels from intraday M15 range               |
//+------------------------------------------------------------------+
void CalcMurrayLevels()
{
   g_MurrayValid = false;
   g_NearMurrayIndex = -1;
   g_NearMurrayDistUSD = 0;
   g_MurrayBiasNote = "Murray: n/a";
   g_MurrayEntryNote = "Entry map: n/a";

   if(!UseMurrayLevels)
      return;

   double hi = 0;
   double lo = 999999;

   if(MurrayUseTodayRange) {
      datetime dayTime = iTime(_Symbol, PERIOD_D1, 0);
      if(dayTime <= 0)
         return;

      MqlRates rates[];
      int copied = CopyRates(_Symbol, PERIOD_M15, dayTime, TimeCurrent(), rates);
      if(copied <= 0)
         return;

      for(int i = 0; i < copied; i++) {
         hi = MathMax(hi, rates[i].high);
         lo = MathMin(lo, rates[i].low);
      }
   } else {
      int bars = MathMax(MurrayLookbackBars, 16);
      int hiIdx = iHighest(_Symbol, PERIOD_M15, MODE_HIGH, bars, 0);
      int loIdx = iLowest (_Symbol, PERIOD_M15, MODE_LOW,  bars, 0);
      if(hiIdx < 0 || loIdx < 0)
         return;

      hi = iHigh(_Symbol, PERIOD_M15, hiIdx);
      lo = iLow (_Symbol, PERIOD_M15, loIdx);
   }

   if(hi <= lo)
      return;

   double step = (hi - lo) / 8.0;
   if(step <= 0)
      return;

   for(int i = 0; i <= 8; i++)
      g_MurrayLevels[i] = lo + step * i;

   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double nearDist = USDtoPriceDist(MurrayNearUSD, BiasBaseLot);
   double bestDist = DBL_MAX;

   for(int i = 0; i <= 8; i++) {
      double dist = MathAbs(bid - g_MurrayLevels[i]);
      if(dist < bestDist) {
         bestDist = dist;
         g_NearMurrayIndex = i;
      }
   }

   g_NearMurrayDistUSD = PriceDistToBaseLotUSD(bestDist);
   g_MurrayValid = true;

   string nearTxt = "M" + IntegerToString(g_NearMurrayIndex) +
                    " @" + DoubleToString(g_MurrayLevels[g_NearMurrayIndex], _Digits);
   if(nearDist > 0 && bestDist <= nearDist)
      nearTxt += " <<";

   if(g_GoldBiasDir > 0) {
      if(g_NearMurrayIndex <= 2)
         g_MurrayEntryNote = "BUY pullback: best zone " + nearTxt;
      else if(g_NearMurrayIndex <= 4)
         g_MurrayEntryNote = "BUY pullback: acceptable " + nearTxt;
      else if(g_NearMurrayIndex <= 6)
         g_MurrayEntryNote = "BUY caution: shallow at " + nearTxt;
      else
         g_MurrayEntryNote = "BUY avoid chasing at " + nearTxt;
      g_MurrayBiasNote = "Bull map: prefer M1-M4 pullbacks";
   } else if(g_GoldBiasDir < 0) {
      if(g_NearMurrayIndex >= 6)
         g_MurrayEntryNote = "SELL pullback: best zone " + nearTxt;
      else if(g_NearMurrayIndex >= 4)
         g_MurrayEntryNote = "SELL pullback: acceptable " + nearTxt;
      else if(g_NearMurrayIndex >= 2)
         g_MurrayEntryNote = "SELL caution: shallow at " + nearTxt;
      else
         g_MurrayEntryNote = "SELL avoid chasing at " + nearTxt;
      g_MurrayBiasNote = "Bear map: prefer M7-M4 pullbacks";
   } else {
      g_MurrayEntryNote = "No bias: nearest " + nearTxt;
      g_MurrayBiasNote = "Wait for bias before Murray entry";
   }
}

//+------------------------------------------------------------------+
//| Gold psychological levels and stop suggestions                   |
//+------------------------------------------------------------------+
void CalcPsychLevels()
{
   g_PsychNote = "Psych: n/a";
   g_PsychStopNote = "Stops: n/a";
   g_PsychBandLow = 0;
   g_PsychBandHigh = 0;
   g_PsychSupport = 0;
   g_PsychResistance = 0;
   g_PsychStop1 = 0;
   g_PsychStop2 = 0;
   g_PsychStop3 = 0;
   g_PsychStopHard = 0;
   g_PsychLadderNote = "Ladder: n/a";
   g_PsychPrevNextNote = "Bands: n/a";

   if(!UsePsychLevels || PsychHundredSize <= 0)
      return;

   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   if(bid <= 0)
      return;

   g_PsychBandLow = MathFloor(bid / PsychHundredSize) * PsychHundredSize;
   g_PsychBandHigh = g_PsychBandLow + PsychHundredSize;
   double prevBandLow = g_PsychBandLow - PsychHundredSize;
   double nextBandHigh = g_PsychBandHigh + PsychHundredSize;
   double ladderStep = PsychHundredSize / 10.0;
   int psychLevel = (ladderStep > 0) ? (int)MathFloor((bid - g_PsychBandLow) / ladderStep) : 0;
   psychLevel = MathMax(0, MathMin(9, psychLevel));

   string zoneQuality = (psychLevel <= 3) ? "BUY area" :
                        (psychLevel <= 5) ? "MID/moderate" :
                        (psychLevel <= 7) ? "SELL moderate" : "SELL area";
   g_PsychLadderNote = "Psych L" + IntegerToString(psychLevel) + " " + zoneQuality +
                       " in " + DoubleToString(g_PsychBandLow, 0) + "-" +
                       DoubleToString(g_PsychBandHigh, 0);
   g_PsychPrevNextNote = "Prev " + DoubleToString(prevBandLow, 0) + "-" +
                         DoubleToString(g_PsychBandLow, 0) + " Next " +
                         DoubleToString(g_PsychBandHigh, 0) + "-" +
                         DoubleToString(nextBandHigh, 0);

   double watch[16];
   int wc = 0;
   watch[wc++] = g_PsychBandLow;
   watch[wc++] = g_PsychBandLow + 6.0;
   watch[wc++] = g_PsychBandLow + 8.0;
   watch[wc++] = g_PsychBandLow + 10.0;
   watch[wc++] = g_PsychBandLow + 12.0;
   watch[wc++] = g_PsychBandLow + 16.0;
   watch[wc++] = g_PsychBandLow + 20.0;
   watch[wc++] = g_PsychBandLow + 30.0;
   watch[wc++] = g_PsychBandHigh;
   watch[wc++] = g_PsychBandHigh + 6.0;
   watch[wc++] = g_PsychBandHigh + 8.0;
   watch[wc++] = g_PsychBandHigh + 12.0;
   watch[wc++] = g_PsychBandHigh + 16.0;
   watch[wc++] = g_PsychBandHigh + 20.0;

   g_PsychResistance = watch[wc - 1];
   for(int i = 0; i < wc; i++) {
      if(watch[i] >= bid) {
         g_PsychResistance = watch[i];
         break;
      }
   }

   g_PsychSupport = watch[0];
   for(int i = 0; i < wc; i++) {
      if(watch[i] <= bid)
         g_PsychSupport = watch[i];
   }

   double nearDist = USDtoPriceDist(PsychNearUSD, BiasBaseLot);
   bool nearRes = (nearDist > 0 && MathAbs(bid - g_PsychResistance) <= nearDist);
   bool nearSup = (nearDist > 0 && MathAbs(bid - g_PsychSupport) <= nearDist);
   double maxStopDist = USDtoPriceDist(PsychMaxStopUSD, BiasBaseLot);
   bool hasCurrentBandSUP = false;
   for(int i = 0; i < g_InterestZoneCount; i++) {
      if(g_InterestZones[i].type > 0 &&
         g_InterestZones[i].price >= g_PsychBandLow &&
         g_InterestZones[i].price <= bid)
         hasCurrentBandSUP = true;
   }

   if(g_GoldBiasDir < 0) {
      double resZone = 0;
      double tpZone = 0;
      bool hasResZone = FindRealizedZone(-1, false, bid, maxStopDist, resZone);
      bool hasTPZone = FindRealizedZone(1, true, bid, 0, tpZone);

      g_PsychStop1 = hasResZone ? resZone : g_PsychResistance;
      g_PsychStop2 = PsychStepAround(g_PsychStop1, false);
      g_PsychStop3 = PsychStepAround(g_PsychStop2, false);
      g_PsychStopHard = g_PsychStop3;

      string stops = "";
      if(maxStopDist <= 0 || MathAbs(g_PsychStop1 - bid) <= maxStopDist) AppendPrice(stops, g_PsychStop1);
      if(maxStopDist <= 0 || MathAbs(g_PsychStop2 - bid) <= maxStopDist) AppendPrice(stops, g_PsychStop2);
      if(maxStopDist <= 0 || MathAbs(g_PsychStop3 - bid) <= maxStopDist) AppendPrice(stops, g_PsychStop3);
      if(stops == "")
         stops = "none <= $" + DoubleToString(PsychMaxStopUSD, 0);

      g_PsychNote = "SELL map: res " + DoubleToString(g_PsychResistance, _Digits) +
                    (nearRes ? " <<" : "") +
                    (hasResZone ? " RES " + DoubleToString(resZone, _Digits) : "");
      g_PsychStopNote = "SL sell: " + stops +
                        (hasTPZone ? " TP SUP " + DoubleToString(tpZone, _Digits) : "");
   } else if(g_GoldBiasDir > 0) {
      double supZone = 0;
      double tpZone = 0;
      bool hasSupZone = FindRealizedZone(1, true, bid, maxStopDist, supZone);
      bool hasTPZone = FindRealizedZone(-1, false, bid, 0, tpZone);

      g_PsychStop1 = hasSupZone ? supZone : g_PsychSupport;
      g_PsychStop2 = PsychStepAround(g_PsychStop1, true);
      g_PsychStop3 = PsychStepAround(g_PsychStop2, true);
      g_PsychStopHard = g_PsychStop3;

      string stops = "";
      if(maxStopDist <= 0 || MathAbs(bid - g_PsychStop1) <= maxStopDist) AppendPrice(stops, g_PsychStop1);
      if(maxStopDist <= 0 || MathAbs(bid - g_PsychStop2) <= maxStopDist) AppendPrice(stops, g_PsychStop2);
      if(maxStopDist <= 0 || MathAbs(bid - g_PsychStop3) <= maxStopDist) AppendPrice(stops, g_PsychStop3);
      if(stops == "")
         stops = "none <= $" + DoubleToString(PsychMaxStopUSD, 0);

      bool buyNeedsProof = (PsychRequireRealizedSUP && bid >= g_PsychBandLow + ladderStep && !hasCurrentBandSUP);
      g_PsychNote = "BUY map: sup " + DoubleToString(g_PsychSupport, _Digits) +
                    (nearSup ? " <<" : "") +
                    (hasSupZone ? " SUP " + DoubleToString(supZone, _Digits) : "");
      if(buyNeedsProof)
         g_PsychNote = "BUY wait: no " + DoubleToString(g_PsychBandLow, 0) + "s SUP";
      g_PsychStopNote = "SL buy: " + stops +
                        (hasTPZone ? " TP RES " + DoubleToString(tpZone, _Digits) : "");
   } else {
      g_PsychNote = "Band " + DoubleToString(g_PsychBandLow, 0) + "-" +
                    DoubleToString(g_PsychBandHigh, 0) +
                    " watch " + DoubleToString(g_PsychSupport, _Digits) +
                    "/" + DoubleToString(g_PsychResistance, _Digits);
      g_PsychStopNote = "Wait for bias before SL map";
   }
}

//+------------------------------------------------------------------+
//| 3i. Daily/Weekly Pivot Points                                    |
//+------------------------------------------------------------------+
void CalcPivots()
{
   if(!UsePivots) return;

   // Daily pivot from yesterday
   double pH = iHigh (_Symbol, PERIOD_D1, 1);
   double pL = iLow  (_Symbol, PERIOD_D1, 1);
   double pC = iClose(_Symbol, PERIOD_D1, 1);

   if(pH > 0 && pL > 0 && pC > 0) {
      g_PP = (pH + pL + pC) / 3.0;
      g_S1 = 2.0 * g_PP - pH;
      g_R1 = 2.0 * g_PP - pL;
      g_S2 = g_PP - (pH - pL);
      g_R2 = g_PP + (pH - pL);
   }

   // Weekly pivot from last completed week
   double wH = iHigh (_Symbol, PERIOD_W1, 1);
   double wL = iLow  (_Symbol, PERIOD_W1, 1);
   double wC = iClose(_Symbol, PERIOD_W1, 1);

   if(wH > 0 && wL > 0 && wC > 0) {
      g_WPP = (wH + wL + wC) / 3.0;
      g_WS1 = 2.0 * g_WPP - wH;
      g_WR1 = 2.0 * g_WPP - wL;
   }
}

//+------------------------------------------------------------------+
//| Run all ICT detections in sequence                               |
//+------------------------------------------------------------------+
void RunICTDetections()
{
   DetectSwingStructure();
   DetectOrderBlocks();
   DetectFairValueGaps();
   DetectLiquiditySweep();
   DetectCRT();
   UpdateSessionLevels();
   DetectMacroBias();
   CalcFibLevels();
   CalcMurrayLevels();
   CalcPsychLevels();
   CalcPivots();
}

//++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++
//  SECTION 4: NAIVE BAYES ENGINE (14-Feature)
//++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++

//+------------------------------------------------------------------+
//| Initialize bin counts per feature                                |
//+------------------------------------------------------------------+
void InitFeatureBins()
{
   // Feature 0:  RSI         → 3 bins (low/mid/high)
   // Feature 1:  MA Cross    → 3 bins (bear/neut/bull)
   // Feature 2:  ATR pctile  → 3 bins (low/norm/high)
   // Feature 3:  Session     → 4 bins (asian/london/ny/off)
   // Feature 4:  Volume      → 3 bins (low/norm/high)
   // Feature 5:  OB prox     → 3 bins (none/nearBull/nearBear)
   // Feature 6:  FVG prox    → 3 bins (none/nearBull/nearBear)
   // Feature 7:  Structure   → 4 bins (BOS-bull/BOS-bear/CHoCH/neut)
   // Feature 8:  LiqSweep    → 3 bins (none/bull/bear)
   // Feature 9:  CRT         → 3 bins (none/bull/bear)
   // Feature 10: H4 Bias     → 3 bins (bear/neut/bull)
   // Feature 11: Candle dir  → 3 bins (bear/doji/bull)
   // Feature 12: Price vs PP → 4 bins (below-S1/S1-PP/PP-R1/above-R1)
   // Feature 13: Fib confl   → 3 bins (none/near0.5/near0.618)
   g_FeatureBins[0]  = 3;
   g_FeatureBins[1]  = 3;
   g_FeatureBins[2]  = 3;
   g_FeatureBins[3]  = 4;
   g_FeatureBins[4]  = 3;
   g_FeatureBins[5]  = 3;
   g_FeatureBins[6]  = 3;
   g_FeatureBins[7]  = 4;
   g_FeatureBins[8]  = 3;
   g_FeatureBins[9]  = 3;
   g_FeatureBins[10] = 3;
   g_FeatureBins[11] = 3;
   g_FeatureBins[12] = 4;
   g_FeatureBins[13] = 3;
}

//+------------------------------------------------------------------+
//| Extract current live features into an array                      |
//+------------------------------------------------------------------+
void GetLiveFeatures(int &out[])
{
   // 0: RSI bin
   out[0] = (g_RSI < 30) ? 0 : (g_RSI > 70) ? 2 : 1;

   // 1: MA cross
   double maGap = g_MAFast - g_MASlow;
   double maThresh = 0.5 * g_PipFactor;
   out[1] = (maGap < -maThresh) ? 0 : (maGap > maThresh) ? 2 : 1;

   // 2: ATR percentile (current vs 50-bar ATR average)
   double atrBuf[50];
   double atrAvg = g_ATR; // fallback
   if(h_ATR14 != INVALID_HANDLE && CopyBuffer(h_ATR14, 0, 1, 50, atrBuf) == 50) {
      double sum = 0;
      for(int i = 0; i < 50; i++) sum += atrBuf[i];
      atrAvg = sum / 50.0;
   }
   double atrRatio = (atrAvg > 0) ? g_ATR / atrAvg : 1.0;
   out[2] = (atrRatio < 0.7) ? 0 : (atrRatio > 1.4) ? 2 : 1;

   // 3: Session
   out[3] = GetSessionBin();

   // 4: Volume
   out[4] = (g_VolRatio < 0.6) ? 0 : (g_VolRatio > 1.5) ? 2 : 1;

   // 5: OB proximity
   out[5] = g_NearBullOB ? 1 : (g_NearBearOB ? 2 : 0);

   // 6: FVG proximity
   out[6] = g_NearBullFVG ? 1 : (g_NearBearFVG ? 2 : 0);

   // 7: Structure state
   if(g_BOS && g_StructureLabel == "BULLISH")       out[7] = 0; // BOS-bull
   else if(g_BOS && g_StructureLabel == "BEARISH")  out[7] = 1; // BOS-bear
   else if(g_CHoCH)                                  out[7] = 2; // CHoCH
   else                                              out[7] = 3; // neutral

   // 8: Liquidity Sweep
   out[8] = g_LiquiditySweep ? (g_SweepDir == 1 ? 1 : 2) : 0;

   // 9: CRT
   out[9] = g_CRT_Bull ? 1 : (g_CRT_Bear ? 2 : 0);

   // 10: H4 macro bias
   out[10] = (g_H4Bias < 0) ? 0 : (g_H4Bias > 0) ? 2 : 1;

   // 11: Current M15 candle direction
   double cO = iOpen (_Symbol, PERIOD_M15, 0);
   double cC = iClose(_Symbol, PERIOD_M15, 0);
   double bodyThresh = 0.3 * g_PipFactor;
   out[11] = (cC < cO - bodyThresh) ? 0 : (cC > cO + bodyThresh) ? 2 : 1;

   // 12: Price vs daily pivot
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   if(g_PP > 0) {
      if(bid < g_S1)       out[12] = 0;
      else if(bid < g_PP)  out[12] = 1;
      else if(bid < g_R1)  out[12] = 2;
      else                 out[12] = 3;
   } else {
      out[12] = 2; // default mid
   }

   // 13: Fibonacci confluence
   out[13] = g_NearFib618 ? 2 : (g_NearFib50 ? 1 : 0);
}

//+------------------------------------------------------------------+
//| Extract features for a historical bar (for training)             |
//+------------------------------------------------------------------+
void GetHistoricalFeatures(int barIdx, int &out[])
{
   // For training, we use simplified versions (some ICT features train as neutral)
   // because full ICT detection on each historical bar would be too expensive.
   // The NB prior from live ICT features still improves prediction quality.

   // 0: RSI
   double rsiBuf[1];
   if(h_RSI != INVALID_HANDLE && CopyBuffer(h_RSI, 0, barIdx, 1, rsiBuf) == 1)
      out[0] = (rsiBuf[0] < 30) ? 0 : (rsiBuf[0] > 70) ? 2 : 1;
   else
      out[0] = 1;

   // 1: MA cross
   double maFBuf[1], maSBuf[1];
   bool haMA = (h_MAFast != INVALID_HANDLE && CopyBuffer(h_MAFast, 0, barIdx, 1, maFBuf) == 1 &&
                h_MASlow != INVALID_HANDLE && CopyBuffer(h_MASlow, 0, barIdx, 1, maSBuf) == 1);
   if(haMA) {
      double gap = maFBuf[0] - maSBuf[0];
      double thresh = 0.5 * g_PipFactor;
      out[1] = (gap < -thresh) ? 0 : (gap > thresh) ? 2 : 1;
   } else out[1] = 1;

   // 2: ATR percentile
   double atrCur[1], atrHist[50];
   bool hasATR = (h_ATR14 != INVALID_HANDLE &&
                  CopyBuffer(h_ATR14, 0, barIdx, 1, atrCur) == 1 &&
                  CopyBuffer(h_ATR14, 0, barIdx + 1, 50, atrHist) == 50);
   if(hasATR) {
      double sum = 0;
      for(int i = 0; i < 50; i++) sum += atrHist[i];
      double avg = sum / 50.0;
      double ratio = (avg > 0) ? atrCur[0] / avg : 1.0;
      out[2] = (ratio < 0.7) ? 0 : (ratio > 1.4) ? 2 : 1;
   } else out[2] = 1;

   // 3: Session at bar time
   datetime barTime = iTime(_Symbol, PERIOD_M15, barIdx);
   out[3] = GetSessionBinAt(barTime);

   // 4: Volume ratio
   long volBuf[51];
   if(CopyTickVolume(_Symbol, PERIOD_M15, barIdx, 51, volBuf) == 51) {
      long vsum = 0;
      for(int i = 1; i <= 50; i++) vsum += volBuf[i];
      double vavg = (double)vsum / 50.0;
      double vr = (vavg > 0) ? (double)volBuf[0] / vavg : 1.0;
      out[4] = (vr < 0.6) ? 0 : (vr > 1.5) ? 2 : 1;
   } else out[4] = 1;

   // 5-9: ICT features → trained as neutral (0) for historical bars
   // These features gain their power from live detection affecting the prior weighting
   out[5] = 0;  // OB
   out[6] = 0;  // FVG
   out[7] = 3;  // Structure = neutral
   out[8] = 0;  // Sweep
   out[9] = 0;  // CRT

   // 10: H4 bias → simplified from H4 candle direction at that time
   double h4O = iOpen (_Symbol, PERIOD_H4, barIdx / 4 + 1);
   double h4C = iClose(_Symbol, PERIOD_H4, barIdx / 4 + 1);
   out[10] = (h4C < h4O - g_PipFactor) ? 0 : (h4C > h4O + g_PipFactor) ? 2 : 1;

   // 11: Candle direction
   double bO = iOpen (_Symbol, PERIOD_M15, barIdx);
   double bC = iClose(_Symbol, PERIOD_M15, barIdx);
   double bThr = 0.3 * g_PipFactor;
   out[11] = (bC < bO - bThr) ? 0 : (bC > bO + bThr) ? 2 : 1;

   // 12: Price vs pivot → approximate from D1 (training simplification)
   double dH = iHigh(_Symbol, PERIOD_D1, barIdx / 96 + 1);  // ~96 M15 bars per day
   double dL = iLow (_Symbol, PERIOD_D1, barIdx / 96 + 1);
   double dC = iClose(_Symbol, PERIOD_D1, barIdx / 96 + 1);
   double pp = (dH + dL + dC) / 3.0;
   double s1 = 2.0 * pp - dH;
   double r1 = 2.0 * pp - dL;
   if(pp > 0) {
      if(bC < s1)       out[12] = 0;
      else if(bC < pp)  out[12] = 1;
      else if(bC < r1)  out[12] = 2;
      else              out[12] = 3;
   } else out[12] = 2;

   // 13: Fib → not available historically, default neutral
   out[13] = 0;
}

//+------------------------------------------------------------------+
//| Build training dataset from history                              |
//+------------------------------------------------------------------+
void BuildTrainingData()
{
   int total = LookbackCandles + Lookahead + 51; // need extra for ATR lookback
   int avail = Bars(_Symbol, PERIOD_M15);
   if(avail < total) {
      Print("[NB] Not enough bars: have ", avail, " need ", total);
      return;
   }

   int nSamples = LookbackCandles - Lookahead;
   if(nSamples <= 0) return;

   ArrayResize(g_TrainFeatures, nSamples * NB_NUM_FEATURES);
   ArrayResize(g_TrainLabels, nSamples);

   // ATR threshold for labelling: |ΔP| > 0.3 × ATR avoids noise
   double atrBuf[1];
   double labelATR = g_ATR; // current ATR as default
   if(h_ATR14 != INVALID_HANDLE && CopyBuffer(h_ATR14, 0, LookbackCandles / 2, 1, atrBuf) == 1)
      labelATR = atrBuf[0];
   double labelThresh = labelATR * 0.3;

   int idx = 0;
   for(int bar = Lookahead; bar < LookbackCandles; bar++) {
      int feats[];
      ArrayResize(feats, NB_NUM_FEATURES);
      GetHistoricalFeatures(bar, feats);

      for(int f = 0; f < NB_NUM_FEATURES; f++)
         g_TrainFeatures[idx * NB_NUM_FEATURES + f] = feats[f];

      // Label
      double futureC = iClose(_Symbol, PERIOD_M15, bar - Lookahead);
      double currC   = iClose(_Symbol, PERIOD_M15, bar);
      double delta   = futureC - currC;

      if(delta > labelThresh)       g_TrainLabels[idx] = NB_BUY;
      else if(delta < -labelThresh) g_TrainLabels[idx] = NB_SELL;
      else                          g_TrainLabels[idx] = NB_HOLD;

      idx++;
   }
   g_SampleCount = idx;
}

//+------------------------------------------------------------------+
//| Train Naive Bayes with Laplace smoothing                         |
//+------------------------------------------------------------------+
void TrainNaiveBayes()
{
   if(g_SampleCount <= 0) return;

   int classCounts[NB_NUM_CLASSES];
   ArrayInitialize(classCounts, 0);

   // Feature counts: [class][feature][bin]
   int fCounts[][NB_NUM_FEATURES * NB_MAX_BINS]; // flattened for MQL5 compat
   ArrayResize(fCounts, NB_NUM_CLASSES);
   for(int c = 0; c < NB_NUM_CLASSES; c++)
      for(int x = 0; x < NB_NUM_FEATURES * NB_MAX_BINS; x++)
         fCounts[c][x] = 0;

   for(int i = 0; i < g_SampleCount; i++) {
      int cls = g_TrainLabels[i];
      if(cls < 0 || cls >= NB_NUM_CLASSES) continue;
      classCounts[cls]++;
      for(int f = 0; f < NB_NUM_FEATURES; f++) {
         int bin = g_TrainFeatures[i * NB_NUM_FEATURES + f];
         if(bin >= 0 && bin < g_FeatureBins[f])
            fCounts[cls][f * NB_MAX_BINS + bin]++;
      }
   }

   // Priors
   for(int c = 0; c < NB_NUM_CLASSES; c++)
      g_Prior[c] = (double)classCounts[c] / (double)g_SampleCount;

   // Likelihoods with Laplace smoothing
   for(int c = 0; c < NB_NUM_CLASSES; c++) {
      for(int f = 0; f < NB_NUM_FEATURES; f++) {
         int nBins = g_FeatureBins[f];
         for(int v = 0; v < NB_MAX_BINS; v++) {
            if(v < nBins)
               g_Likelihood[c][f][v] =
                  ((double)fCounts[c][f * NB_MAX_BINS + v] + 1.0) /
                  ((double)classCounts[c] + (double)nBins);
            else
               g_Likelihood[c][f][v] = 0;
         }
      }
   }

   Print("[NB] Trained on ", g_SampleCount, " samples. Priors: BUY=",
         DoubleToString(g_Prior[NB_BUY]*100,1), "% SELL=",
         DoubleToString(g_Prior[NB_SELL]*100,1), "% HOLD=",
         DoubleToString(g_Prior[NB_HOLD]*100,1), "%");
}

//+------------------------------------------------------------------+
//| Predict: compute class probabilities + confidence                |
//+------------------------------------------------------------------+
int PredictNaiveBayes(int &inputFeats[])
{
   double probs[NB_NUM_CLASSES];
   double total = 0;

   for(int c = 0; c < NB_NUM_CLASSES; c++) {
      double p = g_Prior[c];
      for(int f = 0; f < NB_NUM_FEATURES; f++) {
         int bin = inputFeats[f];
         if(bin >= 0 && bin < g_FeatureBins[f])
            p *= g_Likelihood[c][f][bin];
      }
      probs[c] = p;
      total += p;
   }

   // Normalize to percentages
   if(total > 0) {
      for(int c = 0; c < NB_NUM_CLASSES; c++)
         g_ClassProbs[c] = (probs[c] / total) * 100.0;
   } else {
      g_ClassProbs[0] = 33.3; g_ClassProbs[1] = 33.3; g_ClassProbs[2] = 33.4;
   }

   // Best class
   int best = NB_HOLD;
   double maxP = -1;
   for(int c = 0; c < NB_NUM_CLASSES; c++) {
      if(g_ClassProbs[c] > maxP) { maxP = g_ClassProbs[c]; best = c; }
   }

   g_Confidence = maxP;
   g_Prediction = best;
   return best;
}

//++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++
//  SECTION 5: EXECUTION LOGIC (3-STATE MACHINE)
//++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++

//+------------------------------------------------------------------+
//| Calculate lot size from risk                                     |
//+------------------------------------------------------------------+
double CalculateLotSize(double slDist)
{
   double balance = AccountInfoDouble(ACCOUNT_BALANCE);
   double riskUSD = balance * RiskPercent / 100.0;

   double tickVal  = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE);
   double tickSize = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);

   double lot = 0.01; // fallback
   if(tickVal > 0 && tickSize > 0 && slDist > 0) {
      double slTicks = slDist / tickSize;
      lot = riskUSD / (slTicks * tickVal);
   }

   double minLot  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double maxLot  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   double lotStep = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);

   lot = MathMax(minLot, MathMin(MathMin(maxLot, MaxLotSize), lot));
   if(lotStep > 0)
      lot = MathFloor(lot / lotStep) * lotStep;
   lot = NormalizeDouble(lot, 2);

   return lot;
}

//+------------------------------------------------------------------+
//| Check if we have an open bot position                            |
//+------------------------------------------------------------------+
void CheckOpenPosition()
{
   g_TradeOpen = false;
   g_TradeDir = 0;
   g_TradePnL = 0;
   g_TradeEntry = 0;
   g_TradeSL = 0;
   g_TradeTP = 0;
   g_TradeLot = 0;

   for(int i = PositionsTotal() - 1; i >= 0; i--) {
      if(!posInfo.SelectByIndex(i)) continue;
      if(posInfo.Symbol() != _Symbol) continue;
      if(posInfo.Magic() != NB_MAGIC) continue;

      g_TradeOpen  = true;
      g_TradeDir   = (posInfo.PositionType() == POSITION_TYPE_BUY) ? 1 : -1;
      g_TradeEntry = posInfo.PriceOpen();
      g_TradeSL    = posInfo.StopLoss();
      g_TradeTP    = posInfo.TakeProfit();
      g_TradeLot   = posInfo.Volume();
      g_TradePnL   = posInfo.Profit() + posInfo.Swap() + posInfo.Commission();
      break;
   }
}

//+------------------------------------------------------------------+
//| Track daily stats — reset on new day                             |
//+------------------------------------------------------------------+
void UpdateDailyStats()
{
   MqlDateTime dt;
   TimeToStruct(TimeCurrent(), dt);
   if(dt.day != g_LastTradeDay) {
      g_DailyTrades  = 0;
      g_DailyWins    = 0;
      g_DailyLosses  = 0;
      g_DailyPnL     = 0;
      g_DailyMaxLoss = 0;
      g_LastTradeDay  = dt.day;
   }
}

//+------------------------------------------------------------------+
//| Log a signal to history ring buffer                              |
//+------------------------------------------------------------------+
void LogSignal(string dir, double prob, string result, double pnl)
{
   // Shift array
   for(int i = 4; i > 0; i--)
      g_SignalHistory[i] = g_SignalHistory[i - 1];

   MqlDateTime dt;
   TimeToStruct(TimeCurrent(), dt);
   g_SignalHistory[0].dir     = dir;
   g_SignalHistory[0].timeStr = StringFormat("%02d:%02d", dt.hour, dt.min);
   g_SignalHistory[0].prob    = prob;
   g_SignalHistory[0].result  = result;
   g_SignalHistory[0].pnl     = pnl;

   if(g_SignalHistCount < 5) g_SignalHistCount++;
}

//+------------------------------------------------------------------+
//| Execute the signal state machine                                 |
//+------------------------------------------------------------------+
void ProcessSignals()
{
   UpdateDailyStats();
   CheckOpenPosition();

   // If we have an open trade, just track it — don't open another
   if(g_TradeOpen) {
      g_SignalState = ST_WAITING;
      g_SignalLabel = "MANAGING TRADE";
      return;
   }

   // Gate checks
   if(MaxDailyTrades > 0 && g_DailyTrades >= MaxDailyTrades) {
      g_SignalState = ST_WAITING;
      g_SignalLabel = "DAILY LIMIT";
      return;
   }
   if(MaxDailyLossUSD > 0 && g_DailyPnL < -MaxDailyLossUSD) {
      g_SignalState = ST_WAITING;
      g_SignalLabel = "DAILY LOSS CAP";
      return;
   }

   // Spread check
   long spreadPts = SymbolInfoInteger(_Symbol, SYMBOL_SPREAD);
   double spreadPips = (double)spreadPts * _Point / g_PipFactor;
   if(MaxSpreadPips > 0 && spreadPips > MaxSpreadPips) {
      g_SignalLabel = "SPREAD HIGH (" + DoubleToString(spreadPips, 1) + "p)";
      return;
   }

   // ATR volatility gate
   if(g_ATRPips < ATR_VolatilityGate) {
      g_SignalLabel = "LOW VOLATILITY (ATR " + DoubleToString(g_ATRPips, 1) + "p)";
      return;
   }

   // Get prediction
   int feats[];
   ArrayResize(feats, NB_NUM_FEATURES);
   GetLiveFeatures(feats);
   int pred = PredictNaiveBayes(feats);

   double buyProb  = g_ClassProbs[NB_BUY];
   double sellProb = g_ClassProbs[NB_SELL];

   // Determine target direction and probability
   int    targetDir = 0;
   double targetProb = 0;

   if(pred == NB_BUY && buyProb > MedProbThreshold) {
      targetDir = 1;
      targetProb = buyProb;
   } else if(pred == NB_SELL && sellProb > MedProbThreshold) {
      targetDir = -1;
      targetProb = sellProb;
   }

   if(targetDir == 0) {
      g_SignalState = ST_WAITING;
      g_SignalLabel = "WAITING";
      return;
   }

   // Calculate SL/TP
   double slDist = g_ATR * ATR_SL_Mult * g_VolatilityMult;
   double tpDist = slDist * RR_Ratio;

   // HIGH probability → instant entry
   if(targetProb >= HighProbThreshold) {
      g_SignalState = (targetDir == 1) ? ST_BUY_NOW : ST_SELL_NOW;
      g_SignalLabel = (targetDir == 1) ? "BUY INCOMING" : "SELL INCOMING";
      ExecuteTrade(targetDir, slDist, tpDist, targetProb);
      return;
   }

   // MEDIUM probability → arm PREPARING, wait for HA confirmation
   if(g_SignalState != ST_PREP_BUY && g_SignalState != ST_PREP_SELL) {
      g_SignalState = (targetDir == 1) ? ST_PREP_BUY : ST_PREP_SELL;
      g_SignalLabel = (targetDir == 1) ? "PREPARING BUY" : "PREPARING SELL";
      g_PrepBarCount = 0;
   }

   // Check HA confirmation while in PREPARING state
   if((g_SignalState == ST_PREP_BUY && targetDir == 1) ||
      (g_SignalState == ST_PREP_SELL && targetDir == -1)) {

      bool haConfirm = false;
      if(targetDir == 1)
         haConfirm = g_HA_Bullish;  // topless is bonus, not required
      else
         haConfirm = g_HA_Bearish;

      if(haConfirm) {
         g_SignalState = (targetDir == 1) ? ST_BUY_NOW : ST_SELL_NOW;
         g_SignalLabel = (targetDir == 1) ? "BUY INCOMING (HA OK)" : "SELL INCOMING (HA OK)";
         ExecuteTrade(targetDir, slDist, tpDist, targetProb);
         return;
      }

      // Expire PREPARING after 6 bars
      g_PrepBarCount++;
      if(g_PrepBarCount > 6) {
         g_SignalState = ST_WAITING;
         g_SignalLabel = "WAITING (prep expired)";
      }
   } else {
      // Direction flipped while preparing → reset
      g_SignalState = ST_WAITING;
      g_SignalLabel = "WAITING";
   }
}

//+------------------------------------------------------------------+
//| Execute a trade                                                  |
//+------------------------------------------------------------------+
void ExecuteTrade(int dir, double slDist, double tpDist, double prob)
{
   double lot = CalculateLotSize(slDist);
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);

   trade.SetExpertMagicNumber(NB_MAGIC);
   trade.SetDeviationInPoints(30);

   bool ok = false;
   string tag = "NB_" + (dir == 1 ? "BUY" : "SELL") +
                "_P" + DoubleToString(prob, 0);

   if(dir == 1) {
      double sl = NormalizeDouble(ask - slDist, _Digits);
      double tp = NormalizeDouble(ask + tpDist, _Digits);
      Print("[NB] BUY Prob:", DoubleToString(prob,1), "% Lot:", DoubleToString(lot,2),
            " Ask:", DoubleToString(ask, _Digits),
            " SL:", DoubleToString(sl, _Digits),
            " TP:", DoubleToString(tp, _Digits));
      ok = trade.Buy(lot, _Symbol, ask, sl, tp, tag);
      g_SL_USD = slDist; g_TP_USD = tpDist;
   } else {
      double sl = NormalizeDouble(bid + slDist, _Digits);
      double tp = NormalizeDouble(bid - tpDist, _Digits);
      Print("[NB] SELL Prob:", DoubleToString(prob,1), "% Lot:", DoubleToString(lot,2),
            " Bid:", DoubleToString(bid, _Digits),
            " SL:", DoubleToString(sl, _Digits),
            " TP:", DoubleToString(tp, _Digits));
      ok = trade.Sell(lot, _Symbol, bid, sl, tp, tag);
      g_SL_USD = slDist; g_TP_USD = tpDist;
   }

   if(ok) {
      g_DailyTrades++;
      LogSignal(dir == 1 ? "BUY" : "SELL", prob, "OPEN", 0);
      Print("[NB] Trade opened successfully.");
   } else {
      Print("[NB] Trade FAILED: ", trade.ResultRetcodeDescription());
   }
}

//++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++
//  SECTION 6: DASHBOARD
//++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++

//+------------------------------------------------------------------+
//| Dashboard helper — create/update a label                         |
//+------------------------------------------------------------------+
void DashLine(string suffix, string text,
              int baseX, int baseY, int row, int lineH,
              int corner, color clr, int fontSize)
{
   string name = DASH_PREFIX + suffix;
   int yPos = baseY + row * lineH;
   if(ObjectFind(0, name) < 0)
      ObjectCreate(0, name, OBJ_LABEL, 0, 0, 0);
   ObjectSetInteger(0, name, OBJPROP_CORNER,    corner);
   ObjectSetInteger(0, name, OBJPROP_XDISTANCE, baseX);
   ObjectSetInteger(0, name, OBJPROP_YDISTANCE, yPos);
   ObjectSetString (0, name, OBJPROP_TEXT,       text);
   ObjectSetString (0, name, OBJPROP_FONT,       "Courier New");
   ObjectSetInteger(0, name, OBJPROP_FONTSIZE,   fontSize);
   ObjectSetInteger(0, name, OBJPROP_COLOR,      clr);
   ObjectSetInteger(0, name, OBJPROP_SELECTABLE,  true);
   ObjectSetInteger(0, name, OBJPROP_SELECTED,    false);
   ObjectSetInteger(0, name, OBJPROP_BACK,        false);
   ObjectSetInteger(0, name, OBJPROP_ZORDER,      1);
}

//+------------------------------------------------------------------+
//| Create background panel                                          |
//+------------------------------------------------------------------+
void CreatePanel(string name, int x, int y, int w, int h, int corner, color bgClr, color borderClr)
{
   if(ObjectFind(0, name) < 0) {
      ObjectCreate(0, name, OBJ_RECTANGLE_LABEL, 0, 0, 0);
      ObjectSetInteger(0, name, OBJPROP_CORNER,      corner);
      ObjectSetInteger(0, name, OBJPROP_XDISTANCE,   x);
      ObjectSetInteger(0, name, OBJPROP_YDISTANCE,   y);
      ObjectSetInteger(0, name, OBJPROP_XSIZE,        w);
      ObjectSetInteger(0, name, OBJPROP_YSIZE,        h);
      ObjectSetInteger(0, name, OBJPROP_BGCOLOR,      bgClr);
      ObjectSetInteger(0, name, OBJPROP_BORDER_TYPE,  BORDER_FLAT);
      ObjectSetInteger(0, name, OBJPROP_COLOR,         borderClr);
      ObjectSetInteger(0, name, OBJPROP_BACK,          false);
      ObjectSetInteger(0, name, OBJPROP_ZORDER,        0);
      ObjectSetInteger(0, name, OBJPROP_SELECTABLE,    false);
   }
}

//+------------------------------------------------------------------+
//| Update the full two-column dashboard                             |
//+------------------------------------------------------------------+
void UpdateDashboard()
{
   int cx     = DashboardX;
   int cy     = DashboardY;
   int corner = DashboardCorner;
   int lh     = 17;
   int rx     = cx + 410;   // right column X offset

   // Background panels
   CreatePanel(DASH_PREFIX + "BG_L", MathMax(0, cx - 5), MathMax(0, cy - 5),
               405, 1600, corner, C'8,12,28', C'60,80,120');
   CreatePanel(DASH_PREFIX + "BG_R", MathMax(0, rx - 5), MathMax(0, cy - 5),
               405, 1600, corner, C'8,12,28', C'60,80,120');

   // ======================================================================
   //  LEFT COLUMN — Brain State
   // ======================================================================
   int row = 0;
   string session = GetSession();

   DashLine("00_title", "[ NB GOLD BIAS v2.1 ]",       cx, cy, row, lh, corner, clrWhite, 12); row++;
   DashLine("00b_sym",  _Symbol + "  |  M15",           cx, cy, row, lh, corner, clrCyan,  11);  row++;
   row++;

   DashLine("01_sess",  "Session : " + session,         cx, cy, row, lh, corner, clrCyan, 10); row++;

   // Signal state
   color sigClr = clrGray;
   if(StringFind(g_SignalLabel, "BUY") >= 0)    sigClr = clrLime;
   if(StringFind(g_SignalLabel, "SELL") >= 0)   sigClr = clrRed;
   if(StringFind(g_SignalLabel, "PREP") >= 0)   sigClr = clrYellow;
   DashLine("02_sig",   "Signal  : " + g_SignalLabel,   cx, cy, row, lh, corner, sigClr, 11); row++;

   // Probabilities
   color probClr = (g_Confidence >= HighProbThreshold) ? clrGold :
                   (g_Confidence >= MedProbThreshold) ? clrLime : clrSilver;
   DashLine("02b_p1",  "  BUY  " + DoubleToString(g_ClassProbs[NB_BUY], 1) +
            "%     SELL  " + DoubleToString(g_ClassProbs[NB_SELL], 1) + "%",
            cx, cy, row, lh, corner, clrSilver, 10); row++;
   DashLine("02b_p2",  "  HOLD " + DoubleToString(g_ClassProbs[NB_HOLD], 1) + "%",
            cx, cy, row, lh, corner, clrSilver, 10); row++;

   string confTag = (g_Confidence >= HighProbThreshold) ? " [INSTANT]" :
                    (g_Confidence >= MedProbThreshold)  ? " [ARMED]" : "";
   DashLine("02c_conf", "  Conf  : " + DoubleToString(g_Confidence, 1) + "%" + confTag,
            cx, cy, row, lh, corner, probClr, 10); row++;

   // HA gate status
   string haStr = g_HA_Bullish ? (g_HA_Topless ? "BULL TOPLESS" : "BULL") :
                  g_HA_Bearish ? (g_HA_Bottomless ? "BEAR BOTTOMLESS" : "BEAR") : "NEUTRAL";
   color  haClr = g_HA_Bullish ? clrLime : (g_HA_Bearish ? clrRed : clrGray);
   DashLine("02d_ha",   "  HA    : " + haStr,           cx, cy, row, lh, corner, haClr, 10); row++;

   // Volatility
   string volStr = (g_ATRPips >= ATR_VolatilityGate * 2) ? "HIGH" :
                   (g_ATRPips >= ATR_VolatilityGate) ? "NORMAL" : "LOW";
   color  volClr = (g_ATRPips >= ATR_VolatilityGate * 2) ? clrGold :
                   (g_ATRPips >= ATR_VolatilityGate) ? clrLime : clrRed;
   DashLine("03_vol",   "Volatil : " + volStr + "  ATR=" +
            DoubleToString(g_ATRPips, 1) + "p  x" +
            DoubleToString(g_VolatilityMult, 1),
            cx, cy, row, lh, corner, volClr, 10); row++;
   row++;

   // --- Features section ---
   DashLine("04_fhdr",  "-- Features --",               cx, cy, row, lh, corner, clrDodgerBlue, 9); row++;

   // RSI
   string rsiLbl = (g_RSI < 30) ? " [OVERSOLD]" : (g_RSI > 70) ? " [OVERBOUGHT]" : "";
   color  rsiClr = (g_RSI < 30) ? clrLime : (g_RSI > 70) ? clrRed : clrSilver;
   DashLine("04a_rsi",  "  RSI     : " + DoubleToString(g_RSI, 1) + rsiLbl,
            cx, cy, row, lh, corner, rsiClr, 9); row++;

   // MA cross
   double maGap = PriceToPips(g_MAFast - g_MASlow);
   string maCross = (maGap > 0.5) ? "BULL" : (maGap < -0.5) ? "BEAR" : "FLAT";
   color  maClr = (maGap > 0.5) ? clrLime : (maGap < -0.5) ? clrRed : clrGray;
   DashLine("04b_ma",   "  MA Cross: " + maCross + " (" +
            (maGap >= 0 ? "+" : "") + DoubleToString(maGap, 1) + "p)",
            cx, cy, row, lh, corner, maClr, 9); row++;

   // Volume
   color vrClr = (g_VolRatio >= 2.0) ? clrLime :
                 (g_VolRatio <= 0.5) ? clrRed : clrSilver;
   DashLine("04c_vol",  "  Volume  : " + g_VolumeState +
            " (x" + DoubleToString(g_VolRatio, 1) + ")",
            cx, cy, row, lh, corner, vrClr, 9); row++;

   // Session feature
   DashLine("04d_sf",   "  Session : " + session,       cx, cy, row, lh, corner, clrAqua, 9); row++;
   row++;

   // --- ICT Context section ---
   DashLine("05_ihdr",  "-- ICT Context --",             cx, cy, row, lh, corner, clrDodgerBlue, 9); row++;

   // Structure (BOS/CHoCH)
   color  stClr = (g_StructureLabel == "BULLISH") ? clrLime :
                  (g_StructureLabel == "BEARISH") ? clrRed : clrGray;
   string stStr = g_StructureLabel;
   if(g_BOS)   stStr += " BOS";
   if(g_CHoCH) stStr += " CHoCH!";
   DashLine("05a_str",  "  Struct  : " + stStr,         cx, cy, row, lh, corner, stClr, 9); row++;

   if(g_SwingHigh1 > 0 || g_SwingLow1 > 0) {
      DashLine("05a2_sw", "    SH: " +
               (g_SwingHigh1 > 0 ? DoubleToString(g_SwingHigh1, _Digits) : "n/a") +
               "   SL: " +
               (g_SwingLow1 > 0 ? DoubleToString(g_SwingLow1, _Digits) : "n/a"),
               cx, cy, row, lh, corner, clrSilver, 9); row++;
   } else { DashLine("05a2_sw", "", cx, cy, row, lh, corner, clrGray, 9); row++; }

   // H4 / D1 Bias
   string h4Lbl = (g_H4Bias > 0) ? "BULL" : (g_H4Bias < 0) ? "BEAR" : "NEUT";
   string d1Lbl = (g_D1Bias > 0) ? "BULL" : (g_D1Bias < 0) ? "BEAR" : "NEUT";
   color  h4Clr = (g_H4Bias > 0) ? clrLime : (g_H4Bias < 0) ? clrRed : clrGray;
   DashLine("05b_h4",   "  H4 Bias : " + h4Lbl + "   D1: " + d1Lbl,
            cx, cy, row, lh, corner, h4Clr, 9); row++;
   row++;

   // Gold daily bias and pullback tracker
   DashLine("05bb_hdr", "-- Gold Bias / Pullback --",    cx, cy, row, lh, corner, clrDodgerBlue, 9); row++;
   color biasClr = (g_GoldBiasDir > 0) ? clrLime :
                   (g_GoldBiasDir < 0) ? clrTomato : clrDimGray;
   DashLine("05bb_bias", "  Bias    : " + g_BiasLabel +
            "  Move $" + DoubleToString(g_BiasMoveUSD, 1),
            cx, cy, row, lh, corner, biasClr, 9); row++;

   color changeClr = g_BiasChanged ? clrMagenta :
                     (g_BiasDangerChange ? clrGold : clrSilver);
   DashLine("05bb_chg",  "  Change  : " + g_BiasChangeLabel,
            cx, cy, row, lh, corner, changeClr, 9); row++;

   color pbClr = (g_PullbackLabel == "SAFE ENTRY") ? clrLime :
                 (g_PullbackLabel == "CAUTION EARLY") ? clrGold :
                 (g_PullbackLabel == "WAIT CONFIRM") ? clrOrange :
                 (g_PullbackLabel == "DEEP PULLBACK") ? clrTomato : clrSilver;
   DashLine("05bb_pb",   "  Pullback: $" + DoubleToString(g_PullbackUSD, 1) +
            "  " + g_PullbackLabel,
            cx, cy, row, lh, corner, pbClr, 9); row++;

   DashLine("05bb_ext",  "  Extreme : " + DoubleToString(g_BiasFurthestPrice, _Digits) +
            "  $" + DoubleToString(g_BiasFurthestUSD, 1),
            cx, cy, row, lh, corner, clrSilver, 9); row++;
   DashLine("05bb_hl",   "  Day H/L : " + DoubleToString(g_BiasDayHigh, _Digits) +
            " / " + DoubleToString(g_BiasDayLow, _Digits),
            cx, cy, row, lh, corner, clrSilver, 9); row++;
   row++;

   // Order Blocks
   string obStr = "";
   if(g_BullOB_High > 0)
      obStr += "Bull:" + DoubleToString(g_BullOB_Low, _Digits) +
               "-" + DoubleToString(g_BullOB_High, _Digits);
   if(g_BearOB_High > 0) {
      if(obStr != "") obStr += " ";
      obStr += "Bear:" + DoubleToString(g_BearOB_Low, _Digits) +
               "-" + DoubleToString(g_BearOB_High, _Digits);
   }
   color obClr = g_NearBullOB ? clrLime : (g_NearBearOB ? clrRed : clrGray);
   string obNear = (g_NearBullOB || g_NearBearOB) ? " << NEAR" : "";
   DashLine("05c_ob",   "  OB" + obNear + (obStr != "" ? ":" : " : none"),
            cx, cy, row, lh, corner, obClr, 9); row++;
   if(g_BullOB_High > 0) {
      DashLine("05c_ob2", "    Bull: " + DoubleToString(g_BullOB_Low, _Digits) +
               " - " + DoubleToString(g_BullOB_High, _Digits),
               cx, cy, row, lh, corner, clrLime, 9); row++;
   } else { DashLine("05c_ob2", "", cx, cy, row, lh, corner, clrGray, 9); row++; }
   if(g_BearOB_High > 0) {
      DashLine("05c_ob3", "    Bear: " + DoubleToString(g_BearOB_Low, _Digits) +
               " - " + DoubleToString(g_BearOB_High, _Digits),
               cx, cy, row, lh, corner, clrTomato, 9); row++;
   } else { DashLine("05c_ob3", "", cx, cy, row, lh, corner, clrGray, 9); row++; }

   // FVG
   string fvgStr = IntegerToString(g_FVGCount) + " active";
   if(g_NearBullFVG || g_NearBearFVG) {
      fvgStr += " | Near " + (g_NearBullFVG ? "BULL" : "BEAR") + " " +
                DoubleToString(g_NearestFVGLow, _Digits) + "-" +
                DoubleToString(g_NearestFVGHigh, _Digits);
   }
   color fvgClr = (g_NearBullFVG || g_NearBearFVG) ? clrDodgerBlue : clrGray;
   DashLine("05d_fvg",  "  FVG     : " + IntegerToString(g_FVGCount) + " active",
            cx, cy, row, lh, corner, fvgClr, 9); row++;
   if(g_NearBullFVG || g_NearBearFVG) {
      DashLine("05d_fvg2", "    Near " + (g_NearBullFVG ? "BULL" : "BEAR") + ": " +
               DoubleToString(g_NearestFVGLow, _Digits) + " - " +
               DoubleToString(g_NearestFVGHigh, _Digits),
               cx, cy, row, lh, corner, fvgClr, 9); row++;
   } else { DashLine("05d_fvg2", "", cx, cy, row, lh, corner, clrGray, 9); row++; }

   // Liquidity Sweep
   if(g_LiquiditySweep) {
      DashLine("05e_swp", "  Sweep   : " + g_SweepLevel +
               (g_SweepDir == 1 ? " (expect UP)" : " (expect DN)"),
               cx, cy, row, lh, corner, clrGold, 9);
   } else {
      DashLine("05e_swp", "  Sweep   : none", cx, cy, row, lh, corner, clrDimGray, 9);
   }
   row++;

   // CRT
   if(g_CRT_Bull || g_CRT_Bear) {
      string crtDir = g_CRT_Bull ? "CRT-BULL" : "CRT-BEAR";
      DashLine("05f_crt", "  CRT     : " + crtDir + " @ " +
               DoubleToString(g_CRT_Level, _Digits),
               cx, cy, row, lh, corner, clrGold, 9);
   } else if(g_CRT_Blocked) {
      DashLine("05f_crt", "  CRT     : blocked " + g_CRT_BlockReason,
               cx, cy, row, lh, corner, clrOrange, 9);
   } else {
      DashLine("05f_crt", "  CRT     : none", cx, cy, row, lh, corner, clrDimGray, 9);
   }
   row++;

   // Fibonacci
   if(g_Fib50 > 0) {
      color  fibClr = (g_NearFib618 || g_NearFib50) ? clrGold : clrSilver;
      DashLine("05g_fib",  "  Fib 0.5  : " + DoubleToString(g_Fib50, _Digits) +
               (g_NearFib50 ? "  <<" : ""),
               cx, cy, row, lh, corner, fibClr, 9); row++;
      DashLine("05g_fib2", "  Fib 0.618: " + DoubleToString(g_Fib618, _Digits) +
               (g_NearFib618 ? "  <<" : ""),
               cx, cy, row, lh, corner, fibClr, 9);
   } else {
      DashLine("05g_fib",  "  Fib     : n/a", cx, cy, row, lh, corner, clrDimGray, 9);
      DashLine("05g_fib2", "",                 cx, cy, row, lh, corner, clrGray,    9);
   }
   row++;

   // Murray Math levels
   if(g_MurrayValid) {
      color mClr = (g_NearMurrayIndex >= 0 && g_NearMurrayDistUSD <= MurrayNearUSD) ? clrGold : clrSilver;
      DashLine("05g_mm",   "  Murray  : M" + IntegerToString(g_NearMurrayIndex) +
               " $" + DoubleToString(g_NearMurrayDistUSD, 1) +
               " M0/M8 " + DoubleToString(g_MurrayLevels[0], _Digits) +
               "/" + DoubleToString(g_MurrayLevels[8], _Digits),
               cx, cy, row, lh, corner, mClr, 9); row++;
      DashLine("05g_mm2",  "  M1:" + DoubleToString(g_MurrayLevels[1], _Digits) +
               " M2:" + DoubleToString(g_MurrayLevels[2], _Digits) +
               " M3:" + DoubleToString(g_MurrayLevels[3], _Digits),
               cx, cy, row, lh, corner, clrSilver, 9); row++;
      DashLine("05g_mm3",  "  M4:" + DoubleToString(g_MurrayLevels[4], _Digits) +
               " M5:" + DoubleToString(g_MurrayLevels[5], _Digits) +
               " M6:" + DoubleToString(g_MurrayLevels[6], _Digits),
               cx, cy, row, lh, corner, clrSilver, 9); row++;
   } else {
      DashLine("05g_mm",   "  Murray  : n/a", cx, cy, row, lh, corner, clrDimGray, 9); row++;
      DashLine("05g_mm2",  "",                cx, cy, row, lh, corner, clrGray, 9); row++;
      DashLine("05g_mm3",  "",                cx, cy, row, lh, corner, clrGray, 9); row++;
   }

   // Pivots
   if(g_PP > 0) {
      DashLine("05h_pvt",  "  Pivot PP: " + DoubleToString(g_PP, _Digits),
               cx, cy, row, lh, corner, clrAqua, 9); row++;
      DashLine("05h_pvt2", "  S1: " + DoubleToString(g_S1, _Digits) +
               "   R1: " + DoubleToString(g_R1, _Digits),
               cx, cy, row, lh, corner, clrAqua, 9);
   } else {
      DashLine("05h_pvt",  "  Pivot   : n/a", cx, cy, row, lh, corner, clrDimGray, 9);
      DashLine("05h_pvt2", "",                 cx, cy, row, lh, corner, clrGray,    9);
   }
   row++;

   // Session AMD levels
   color asianClr = (g_AsianBias > 0) ? clrLime : (g_AsianBias < 0) ? clrTomato : clrDimGray;
   color londonClr = (g_LondonBias > 0) ? clrLime : (g_LondonBias < 0) ? clrTomato : clrDimGray;
   color nyClr = (g_NYBias > 0) ? clrLime : (g_NYBias < 0) ? clrTomato : clrDimGray;

   DashLine("05i_amd",  SessionDashText("Asian ", g_AsianOpen, g_AsianHigh, g_AsianLow,
            g_AsianBias, AsianStartHour),
            cx, cy, row, lh, corner, asianClr, 9); row++;
   DashLine("05i_amd2", SessionDashText("London", g_LondonOpen, g_LondonHigh, g_LondonLow,
            g_LondonBias, LondonStartHour),
            cx, cy, row, lh, corner, londonClr, 9); row++;
   DashLine("05i_amd3", SessionDashText("NY    ", g_NYOpen, g_NYHigh, g_NYLow,
            g_NYBias, NewYorkStartHour),
            cx, cy, row, lh, corner, nyClr, 9); row++;

   // Prev day
   if(g_PrevDayHigh > 0) {
      DashLine("05j_pd", "  PrevDay H: " + DoubleToString(g_PrevDayHigh, _Digits) +
               "  L: " + DoubleToString(g_PrevDayLow, _Digits),
               cx, cy, row, lh, corner, clrYellow, 9);
   } else {
      DashLine("05j_pd", "  PrevDay  : n/a", cx, cy, row, lh, corner, clrDimGray, 9);
   }
   row++;

   // Resize left panel
   int leftHeight = row * lh + 10;
   ObjectSetInteger(0, DASH_PREFIX + "BG_L", OBJPROP_YSIZE, leftHeight);

   // ======================================================================
   //  RIGHT COLUMN — Trade + Performance
   // ======================================================================
   int rowR = 0;

   DashLine("R_title", "[ TRADE & STATS ]",  rx, cy, rowR, lh, corner, clrWhite, 12); rowR++;
   rowR++;

   // --- Open trade info ---
   if(g_TradeOpen) {
      string dirStr = (g_TradeDir == 1) ? "[BUY]" : "[SELL]";
      color  dirClr = (g_TradeDir == 1) ? clrLime  : clrTomato;
      string pnlStr = (g_TradePnL >= 0 ? "+$" : "-$") + DoubleToString(MathAbs(g_TradePnL), 2);

      DashLine("R_trade",  dirStr + "  " + DoubleToString(g_TradeLot, 2) + " lots   Net: " + pnlStr,
               rx, cy, rowR, lh, corner, dirClr, 11); rowR++;
      DashLine("R_entry",  "  Entry : " + DoubleToString(g_TradeEntry, _Digits),
               rx, cy, rowR, lh, corner, clrWhite, 10); rowR++;
      DashLine("R_sltp",   "  SL    : " + DoubleToString(g_TradeSL, _Digits),
               rx, cy, rowR, lh, corner, clrTomato, 10); rowR++;
      DashLine("R_tp",     "  TP    : " + DoubleToString(g_TradeTP, _Digits),
               rx, cy, rowR, lh, corner, clrLime, 10); rowR++;
      double rr = 0;
      if(g_SL_USD > 0) rr = g_TP_USD / g_SL_USD;
      DashLine("R_rr",     "  RR: " + DoubleToString(rr, 1) +
               "   SL: " + DoubleToString(PriceToPips(g_SL_USD), 1) + "p" +
               "  TP: " + DoubleToString(PriceToPips(g_TP_USD), 1) + "p",
               rx, cy, rowR, lh, corner, clrSilver, 10); rowR++;
   } else {
      DashLine("R_trade",  "Trade  : NONE",  rx, cy, rowR, lh, corner, clrGray, 11); rowR++;
      DashLine("R_entry",  "",               rx, cy, rowR, lh, corner, clrGray, 10); rowR++;
      DashLine("R_sltp",   "",               rx, cy, rowR, lh, corner, clrGray, 10); rowR++;
      DashLine("R_tp",     "",               rx, cy, rowR, lh, corner, clrGray, 10); rowR++;
      DashLine("R_rr",     "",               rx, cy, rowR, lh, corner, clrGray, 10); rowR++;
   }
   rowR++;

   // --- Today's stats ---
   DashLine("R_dhdr",  "-- Today --",                    rx, cy, rowR, lh, corner, clrDodgerBlue, 9); rowR++;
   DashLine("R_dtrd",  "  Trades: " + IntegerToString(g_DailyTrades) +
            "   W: " + IntegerToString(g_DailyWins) +
            "   L: " + IntegerToString(g_DailyLosses),
            rx, cy, rowR, lh, corner, clrSilver, 9); rowR++;
   DashLine("R_dpnl",  "  Net P&L : " + (g_DailyPnL >= 0 ? "+$" : "-$") + DoubleToString(MathAbs(g_DailyPnL), 2),
            rx, cy, rowR, lh, corner, (g_DailyPnL >= 0 ? clrLime : clrRed), 9); rowR++;
   DashLine("R_dmxl",  "  Max Loss: -$" + DoubleToString(MathAbs(g_DailyMaxLoss), 2),
            rx, cy, rowR, lh, corner, clrTomato, 9); rowR++;
   rowR++;

   // --- Account ---
   DashLine("R_ahdr",  "-- Account --",                  rx, cy, rowR, lh, corner, clrDodgerBlue, 9); rowR++;
   double bal = AccountInfoDouble(ACCOUNT_BALANCE);
   double eq  = AccountInfoDouble(ACCOUNT_EQUITY);
   double dd  = (bal > 0) ? ((bal - eq) / bal) * 100.0 : 0;
   DashLine("R_bal",   "  Balance  : $" + DoubleToString(bal, 2),
            rx, cy, rowR, lh, corner, clrWhite, 9); rowR++;
   DashLine("R_eq",    "  Equity   : $" + DoubleToString(eq, 2),
            rx, cy, rowR, lh, corner, clrWhite, 9); rowR++;
   color ddClr = (dd > 3.0) ? clrRed : (dd > 1.0) ? clrOrange : clrLime;
   DashLine("R_dd",    "  Drawdown : " + DoubleToString(dd, 1) + "%",
            rx, cy, rowR, lh, corner, ddClr, 9); rowR++;
   rowR++;

   // --- Market info ---
   DashLine("R_mhdr",  "-- Market --",                   rx, cy, rowR, lh, corner, clrDodgerBlue, 9); rowR++;
   long spPts = SymbolInfoInteger(_Symbol, SYMBOL_SPREAD);
   double spPips = (double)spPts * _Point / g_PipFactor;
   DashLine("R_mkt",   "  Spread  : " + DoubleToString(spPips, 1) + "p" +
            "   ATR14 : " + DoubleToString(g_ATRPips, 1) + "p",
            rx, cy, rowR, lh, corner, clrSilver, 9); rowR++;
   DashLine("R_mkt2",  "  Volume  : x" + DoubleToString(g_VolRatio, 1) +
            "   (" + g_VolumeState + ")",
            rx, cy, rowR, lh, corner, clrSilver, 9); rowR++;
   rowR++;

   // --- Gold bias summary ---
   DashLine("R_bhdr",  "-- Gold Bias --",                rx, cy, rowR, lh, corner, clrDodgerBlue, 9); rowR++;
   color rBiasClr = (g_GoldBiasDir > 0) ? clrLime :
                    (g_GoldBiasDir < 0) ? clrTomato : clrDimGray;
   DashLine("R_bias",  "  Bias    : " + g_BiasLabel +
            "  $" + DoubleToString(g_BiasMoveUSD, 1) + "/" +
            DoubleToString(BiasConfirmUSD, 0),
            rx, cy, rowR, lh, corner, rBiasClr, 9); rowR++;
   color rPbClr = (g_PullbackLabel == "SAFE ENTRY") ? clrLime :
                  (g_PullbackLabel == "CAUTION EARLY") ? clrGold :
                  (g_PullbackLabel == "WAIT CONFIRM") ? clrOrange :
                  (g_PullbackLabel == "DEEP PULLBACK") ? clrTomato : clrSilver;
   DashLine("R_pb",    "  Pullback: $" + DoubleToString(g_PullbackUSD, 1) +
            "  " + g_PullbackLabel,
            rx, cy, rowR, lh, corner, rPbClr, 9); rowR++;
   DashLine("R_chg",   "  State   : " + g_BiasChangeLabel,
            rx, cy, rowR, lh, corner, changeClr, 9); rowR++;
   rowR++;

   // --- NB Training info ---
   DashLine("R_thdr",  "-- Brain --",                    rx, cy, rowR, lh, corner, clrDodgerBlue, 9); rowR++;
   DashLine("R_tsmp",  "  Samples  : " + IntegerToString(g_SampleCount),
            rx, cy, rowR, lh, corner, (g_SampleCount > 0 ? clrAqua : clrOrange), 9); rowR++;
   DashLine("R_tinfo", "  Priors   : B:" + DoubleToString(g_Prior[NB_BUY]*100,0) +
            "%  S:" + DoubleToString(g_Prior[NB_SELL]*100,0) +
            "%  H:" + DoubleToString(g_Prior[NB_HOLD]*100,0) + "%",
            rx, cy, rowR, lh, corner, clrAqua, 9); rowR++;
   rowR++;

   // --- Market map ---
   DashLine("R_shdr",  "-- Murray / Psych Map --",       rx, cy, rowR, lh, corner, clrDodgerBlue, 9); rowR++;
   color mmClr = (g_GoldBiasDir > 0) ? clrLime : (g_GoldBiasDir < 0) ? clrTomato : clrSilver;
   DashLine("R_sh0",   "  " + g_MurrayBiasNote,
            rx, cy, rowR, lh, corner, mmClr, 9); rowR++;
   DashLine("R_sh1",   "  " + g_MurrayEntryNote,
            rx, cy, rowR, lh, corner, mmClr, 9); rowR++;
   DashLine("R_sh2",   "  " + g_PsychNote,
            rx, cy, rowR, lh, corner, clrGold, 9); rowR++;
   DashLine("R_sh3",   "  " + g_PsychStopNote,
            rx, cy, rowR, lh, corner, clrSilver, 9); rowR++;
   DashLine("R_sh4",   "  " + g_PsychLadderNote,
            rx, cy, rowR, lh, corner, clrAqua, 9); rowR++;
   DashLine("R_sh5",   "  " + g_PsychPrevNextNote,
            rx, cy, rowR, lh, corner, clrAqua, 9); rowR++;

   int zoneSlots = MathMin(MaxInterestZones, 8);
   int shownZones = MathMin(g_InterestZoneCount, zoneSlots);
   for(int z = 0; z < shownZones; z++) {
      color zClr = (g_InterestZones[z].breakWarning ? clrOrange :
                   (g_InterestZones[z].type > 0 ? clrLime : clrTomato));
      DashLine("R_sh" + IntegerToString(6 + z), InterestZoneText(z),
               rx, cy, rowR, lh, corner, zClr, 9); rowR++;
   }
   for(int z = shownZones; z < zoneSlots; z++) {
      DashLine("R_sh" + IntegerToString(6 + z), "", rx, cy, rowR, lh, corner, clrGray, 9); rowR++;
   }

   // Resize right panel
   int rightHeight = rowR * lh + 10;
   ObjectSetInteger(0, DASH_PREFIX + "BG_R", OBJPROP_YSIZE, rightHeight);

   ChartRedraw(0);
}

//+------------------------------------------------------------------+
//| Remove all dashboard objects                                     |
//+------------------------------------------------------------------+
void CleanupDashboard()
{
   ObjectsDeleteAll(0, DASH_PREFIX, -1, -1);
   ChartRedraw(0);
}

//++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++
//  SECTION 7: EA EVENT HANDLERS
//++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++++

//+------------------------------------------------------------------+
//| Expert initialization                                            |
//+------------------------------------------------------------------+
int OnInit()
{
   // Detect symbol characteristics
   DetectSymbolProfile();

   // Create indicator handles
   h_RSI      = iRSI   (_Symbol, PERIOD_M15, 14, PRICE_CLOSE);
   h_MAFast   = iMA    (_Symbol, PERIOD_M15, 10, 0, MODE_SMA, PRICE_CLOSE);
   h_MASlow   = iMA    (_Symbol, PERIOD_M15, 30, 0, MODE_SMA, PRICE_CLOSE);
   h_ATR14    = iATR   (_Symbol, PERIOD_M15, 14);
   h_ATR14_H1 = iATR   (_Symbol, PERIOD_H1, 14);
   h_EMA200_D1= iMA    (_Symbol, PERIOD_D1, 200, 0, MODE_EMA, PRICE_CLOSE);

   if(h_RSI == INVALID_HANDLE || h_MAFast == INVALID_HANDLE ||
      h_MASlow == INVALID_HANDLE || h_ATR14 == INVALID_HANDLE) {
      Print("[NB] CRITICAL: Failed to create indicator handles!");
      return(INIT_FAILED);
   }

   // Initialize OB/FVG arrays
   ArrayResize(g_BullOBs, 4);
   ArrayResize(g_BearOBs, 4);
   ArrayResize(g_FVGs, 20);

   // Init NB bin structure
   InitFeatureBins();

   // Set magic number
   trade.SetExpertMagicNumber(NB_MAGIC);

   // Initial training (delayed — need indicator buffers populated)
   g_LastBarTime = 0; // Set to 0 so first tick triggers immediate training

   // Dashboard refresh timer (1 Hz)
   EventSetTimer(1);

   // Force initial dashboard
   UpdateGoldBiasPullback();
   UpdateInterestZones();
   CalcMurrayLevels();
   CalcPsychLevels();
   UpdateDashboard();

   Print("[NB] Naive Bayes Gold Bias Pullback EA v2.1 initialized on ", _Symbol,
         " | VolMult=", DoubleToString(g_VolatilityMult, 1),
         " | PipFactor=", DoubleToString(g_PipFactor, _Digits));

   return(INIT_SUCCEEDED);
}

//+------------------------------------------------------------------+
//| Expert deinitialization                                          |
//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
   EventKillTimer();
   CleanupDashboard();

   // Release handles
   if(h_RSI      != INVALID_HANDLE) IndicatorRelease(h_RSI);
   if(h_MAFast   != INVALID_HANDLE) IndicatorRelease(h_MAFast);
   if(h_MASlow   != INVALID_HANDLE) IndicatorRelease(h_MASlow);
   if(h_ATR14    != INVALID_HANDLE) IndicatorRelease(h_ATR14);
   if(h_ATR14_H1 != INVALID_HANDLE) IndicatorRelease(h_ATR14_H1);
   if(h_EMA200_D1!= INVALID_HANDLE) IndicatorRelease(h_EMA200_D1);
}

//+------------------------------------------------------------------+
//| Timer event — dashboard refresh at 1 Hz                          |
//+------------------------------------------------------------------+
void OnTimer()
{
   UpdateGoldBiasPullback();
   UpdateInterestZones();
   CalcMurrayLevels();
   CalcPsychLevels();
   UpdateDashboard();
}

//+------------------------------------------------------------------+
//| Expert tick function — main loop                                 |
//+------------------------------------------------------------------+
void OnTick()
{
   // Refresh indicators
   RefreshIndicators();
   ComputeHeikenAshi();
   UpdateGoldBiasPullback();
   UpdateInterestZones();

   // Detect new bar for re-training
   datetime currentBar = iTime(_Symbol, PERIOD_M15, 0);
   if(currentBar != g_LastBarTime) {
      g_LastBarTime = currentBar;
      g_BarsSinceRetrain++;

      if(g_BarsSinceRetrain >= RetrainEveryBars) {
         g_BarsSinceRetrain = 0;
         BuildTrainingData();
         TrainNaiveBayes();
      }

      // Check if a trade was closed on the bar that just closed
      // (simple detection: if we had a trade and now don't)
      static bool prevTradeOpen = false;
      CheckOpenPosition();
      if(prevTradeOpen && !g_TradeOpen) {
         // Trade was closed — update daily stats
         // We check deal history to get result
         UpdateClosedTradeStats();
      }
      prevTradeOpen = g_TradeOpen;
   }

   // Run ICT detection
   RunICTDetections();

   // Process signal state machine
   ProcessSignals();
}

//+------------------------------------------------------------------+
//| Check recent deal history for closed trade stats                 |
//+------------------------------------------------------------------+
void UpdateClosedTradeStats()
{
   // Look at the last deal in history to see if our magic closed
   datetime from = TimeCurrent() - 3600;  // last hour
   datetime to   = TimeCurrent();
   HistorySelect(from, to);

   int totalDeals = HistoryDealsTotal();
   for(int i = totalDeals - 1; i >= 0; i--) {
      ulong ticket = HistoryDealGetTicket(i);
      if(ticket == 0) continue;

      long magic = HistoryDealGetInteger(ticket, DEAL_MAGIC);
      if(magic != NB_MAGIC) continue;

      long entry = HistoryDealGetInteger(ticket, DEAL_ENTRY);
      if(entry != DEAL_ENTRY_OUT) continue;

      double profit = HistoryDealGetDouble(ticket, DEAL_PROFIT) +
                      HistoryDealGetDouble(ticket, DEAL_SWAP) +
                      HistoryDealGetDouble(ticket, DEAL_COMMISSION);

      g_DailyPnL += profit;
      if(profit >= 0) g_DailyWins++;
      else {
         g_DailyLosses++;
         if(profit < g_DailyMaxLoss) g_DailyMaxLoss = profit;
      }

      // Update signal history
      if(g_SignalHistCount > 0) {
         g_SignalHistory[0].result = (profit >= 0) ? "TP" : "SL";
         g_SignalHistory[0].pnl = profit;
      }

      break; // only process the most recent
   }
}
