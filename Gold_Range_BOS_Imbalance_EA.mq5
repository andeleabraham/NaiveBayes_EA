//+------------------------------------------------------------------+
//| Gold Range BOS Imbalance EA v2.0                                  |
//| Range -> Break of Structure -> Imbalance -> Entry                 |
//| Now filtered by a daily Gold Bias / Pullback tracker              |
//| Designed for XAUUSD / Gold                                        |
//+------------------------------------------------------------------+
#property copyright   "Range BOS Imbalance EA"
#property version     "2.00"
#property strict

#include <Trade\Trade.mqh>
#include <Trade\PositionInfo.mqh>

CTrade        trade;
CPositionInfo posInfo;

input group "=== RANGE / BOS / IMBALANCE SETTINGS ==="
input int    RangeBars              = 40;       // Bars used to define range
input int    BOSLookbackBars        = 20;       // Swing pivot lookback for BOS
input int    SessionStartHour       = 8;        // London session start (server time)
input int    SessionEndHour         = 17;       // London session end (server time)
input double MinRangeSizePoints     = 120.0;    // Min range in points before trading
input double BOSBufferPoints        = 8.0;      // Buffer after BOS break before entry
input double ImbalanceThreshold     = 0.55;     // Strong directional candle imbalance level
input double RetestTolerancePoints  = 12.0;     // Allowed pullback after BOS
input double MaxSpreadPoints        = 25.0;     // Block entries if spread is too high
input double RiskPercent            = 1.0;      // % risk of account per trade
input double TP_RR                  = 2.0;      // TP relative to SL
input double MaxLot                 = 0.50;     // Maximum allowed lot size
input int    SlippagePoints         = 20;       // Order slippage in points
input int    MaxPositions           = 1;        // Max simultaneous positions per side

input group "=== FILTERS ==="
input bool   UseSessionFilter       = true;     // Only trade within active session window
input bool   RequireBullishClose    = true;     // Prefer closes in direction of setup
input bool   RequireImbalance       = true;     // Force imbalance confirmation before entry
input bool   AllowBreakoutEntries   = true;     // Allow entry when price is still beyond the BOS level (momentum)
input bool   AllowRetestEntries     = true;     // Allow entry when price pulls back into the retest zone

input group "=== GOLD BIAS / PULLBACK FILTER ==="
input double BiasBaseLot            = 0.01;     // Normalize gold move value to this lot size
input double BiasConfirmUSD         = 30.0;     // Direction confirmed after this move from day open
input double BiasOpenRetestUSD      = 2.0;      // Near day open after confirmation = danger zone
input double PullbackSafeMinUSD     = 20.0;     // Safer pullback lower band
input double PullbackSafeMaxUSD     = 30.0;     // Safer pullback upper band
input double PullbackCautionMinUSD  = 15.0;     // Early/caution pullback lower band
input double PullbackCautionMaxUSD  = 18.0;     // Early/caution pullback upper band
input bool   RequireBiasAlignment   = true;     // Only trade BOS breakouts that agree with the daily gold bias
input bool   BlockOnBiasDangerZone  = true;     // Skip entries while price re-tests the day open after confirmation
input bool   RequirePullbackConfirm = true;     // MA/RSI must agree with bias direction before entering
input int    MaxBiasChangesPerDay   = 3;        // Stop new entries after this many bias flips (choppy day guard)

input group "=== DASHBOARD POSITION ==="
input int    DashboardCorner    = 0;
input int    DashboardX         = 10;
input int    DashboardY         = 20;

//=====================================================================
// GLOBAL STATE - Range / BOS / Imbalance
//=====================================================================
string g_CommentText   = "Gold Range BOS Imbalance EA";
string g_DashPrefix    = "GB_EA_";
int    g_LastBarTime   = 0;
int    g_TradeMagic    = 230101;

// --- Live position tracking (for the dashboard's right column) ---
bool   g_TradeOpen  = false;
int    g_TradeDir   = 0;      // 1 = buy, -1 = sell
double g_TradeEntry = 0;
double g_TradeSL    = 0;
double g_TradeTP    = 0;
double g_TradeLot   = 0;
double g_TradePnL   = 0;

double g_RangeHigh = 0.0;
double g_RangeLow  = 0.0;
double g_BOSBullLevel = 0.0;
double g_BOSBearLevel = 0.0;
double g_LastSwingHigh = 0.0;
double g_LastSwingLow  = 0.0;
double g_TrendBias = 0.0; // 1 bullish, -1 bearish, 0 neutral

double g_BullImbalance = 0.0;
double g_BearImbalance = 0.0;

double g_LongSetupPrice  = 0.0;
double g_ShortSetupPrice = 0.0;
bool   g_LongReady  = false;
bool   g_ShortReady = false;
bool   g_LongIsRetest  = false;
bool   g_ShortIsRetest = false;

//=====================================================================
// GLOBAL STATE - Gold Bias / Pullback tracker
//=====================================================================
double g_PipFactor = 0.0;

datetime g_BiasDayTime  = 0;
double   g_BiasDayOpen  = 0;
double   g_BiasDayHigh  = 0;
double   g_BiasDayLow   = 0;
int      g_GoldBiasDir  = 0;          // 1=bull, -1=bear, 0=unconfirmed
bool     g_BiasConfirmed = false;
bool     g_BiasDangerChange = false;
bool     g_BiasChanged  = false;
int      g_BiasChangeCount = 0;
double   g_BiasMoveUSD  = 0;
double   g_BiasFurthestPrice = 0;
double   g_BiasFurthestUSD   = 0;
double   g_PullbackUSD  = 0;
string   g_BiasLabel       = "UNCONFIRMED";
string   g_BiasChangeLabel = "WAITING";
string   g_PullbackLabel   = "WAIT";
bool     g_PullbackConfirmed = false;

//=====================================================================
// GLOBAL STATE - lightweight indicators for pullback confirmation
//=====================================================================
int    h_RSI    = INVALID_HANDLE;
int    h_MAFast = INVALID_HANDLE;
int    h_MASlow = INVALID_HANDLE;
double g_RSI    = 50.0;
double g_MAFast = 0.0;
double g_MASlow = 0.0;

//=====================================================================
// Utility functions
//=====================================================================
int GetPipPoints()
{
   if(_Digits == 3 || _Digits == 2) return(10);
   if(_Digits == 5 || _Digits == 4) return(100);
   return(10);
}

double GetPointSize()
{
   return(_Point);
}

double GetATRValue(int period, ENUM_TIMEFRAMES timeframe)
{
   int handle = iATR(_Symbol, timeframe, period);
   if(handle == INVALID_HANDLE) return(0.0);
   double atrArray[];
   ArraySetAsSeries(atrArray, true);
   if(CopyBuffer(handle, 0, 0, 1, atrArray) <= 0)
   {
      IndicatorRelease(handle);
      return(0.0);
   }
   double atr = atrArray[0];
   IndicatorRelease(handle);
   return(atr);
}

bool IsGoldSymbol()
{
   string sym = _Symbol;
   return(StringFind(sym, "XAU") >= 0 || StringFind(sym, "GOLD") >= 0);
}

bool IsSessionOpen()
{
   if(!UseSessionFilter) return(true);

   MqlDateTime tm;
   TimeToStruct(TimeCurrent(), tm);
   int hour = tm.hour;

   if(SessionStartHour <= SessionEndHour)
      return(hour >= SessionStartHour && hour < SessionEndHour);

   return(hour >= SessionStartHour || hour < SessionEndHour);
}

bool IsSpreadOk()
{
   double spreadPoints = (SymbolInfoInteger(_Symbol, SYMBOL_SPREAD) * _Point);
   return(spreadPoints <= MaxSpreadPoints * _Point);
}

int CountDirectionPositions(int direction)
{
   int count = 0;
   for(int idx = PositionsTotal() - 1; idx >= 0; idx--)
   {
      ulong ticket = PositionGetTicket(idx);
      if(ticket == 0) continue;
      if(!PositionSelectByTicket(ticket)) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if(PositionGetInteger(POSITION_MAGIC) != g_TradeMagic) continue;
      int ptype = (int)PositionGetInteger(POSITION_TYPE);
      if(ptype == POSITION_TYPE_BUY && direction == 1) count++;
      if(ptype == POSITION_TYPE_SELL && direction == -1) count++;
   }
   return(count);
}

//+------------------------------------------------------------------+
//| Refresh live open-position info for this EA (magic + symbol)     |
//+------------------------------------------------------------------+
void CheckOpenPosition()
{
   g_TradeOpen  = false;
   g_TradeDir   = 0;
   g_TradeEntry = 0;
   g_TradeSL    = 0;
   g_TradeTP    = 0;
   g_TradeLot   = 0;
   g_TradePnL   = 0;

   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      if(!posInfo.SelectByIndex(i)) continue;
      if(posInfo.Symbol() != _Symbol) continue;
      if(posInfo.Magic() != g_TradeMagic) continue;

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
//| Convert a USD amount (at BiasBaseLot) into a price distance      |
//+------------------------------------------------------------------+
double USDtoPriceDist(double usdAmount, double lot)
{
   double tickVal  = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE);
   double tickSize = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   if(tickVal <= 0 || tickSize <= 0 || lot <= 0)
   {
      double pipValue = 10.0 * lot;
      if(pipValue <= 0) return(0.0);
      double pips = usdAmount / pipValue;
      return(pips * g_PipFactor);
   }
   double pricePerUSD = tickSize / (tickVal * lot);
   return(usdAmount * pricePerUSD);
}

//+------------------------------------------------------------------+
//| Convert a price distance into account-currency value at base lot |
//+------------------------------------------------------------------+
double PriceDistToBaseLotUSD(double dist)
{
   double tickVal  = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE);
   double tickSize = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   if(tickVal <= 0 || tickSize <= 0 || BiasBaseLot <= 0)
      return(0.0);

   return(MathAbs(dist) / tickSize * tickVal * BiasBaseLot);
}

//+------------------------------------------------------------------+
//| Refresh RSI / MA values used for pullback confirmation           |
//+------------------------------------------------------------------+
void RefreshBiasIndicators()
{
   double buf[1];
   if(h_RSI    != INVALID_HANDLE && CopyBuffer(h_RSI, 0, 0, 1, buf) == 1) g_RSI = buf[0];
   if(h_MAFast != INVALID_HANDLE && CopyBuffer(h_MAFast, 0, 0, 1, buf) == 1) g_MAFast = buf[0];
   if(h_MASlow != INVALID_HANDLE && CopyBuffer(h_MASlow, 0, 0, 1, buf) == 1) g_MASlow = buf[0];
}

//+------------------------------------------------------------------+
//| Basic continuation confirmation for pullback entries             |
//+------------------------------------------------------------------+
bool HasPullbackConfirmation(int dir)
{
   if(dir > 0)
      return(g_MAFast > g_MASlow || g_RSI > 50.0);
   if(dir < 0)
      return(g_MAFast < g_MASlow || g_RSI < 50.0);
   return(false);
}

//+------------------------------------------------------------------+
//| Reset the daily gold bias tracker                                 |
//+------------------------------------------------------------------+
void ResetGoldBiasTracker(datetime dayTime, double dayOpen)
{
   g_BiasDayTime  = dayTime;
   g_BiasDayOpen  = dayOpen;
   g_BiasDayHigh  = dayOpen;
   g_BiasDayLow   = dayOpen;
   g_GoldBiasDir  = 0;
   g_BiasConfirmed = false;
   g_BiasDangerChange = false;
   g_BiasChanged  = false;
   g_BiasChangeCount = 0;
   g_BiasMoveUSD  = 0;
   g_BiasFurthestPrice = dayOpen;
   g_BiasFurthestUSD   = 0;
   g_PullbackUSD  = 0;
   g_BiasLabel       = "UNCONFIRMED";
   g_BiasChangeLabel = "WAITING";
   g_PullbackLabel   = "WAIT";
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
   g_BiasDayLow  = dayOpen;
   g_GoldBiasDir = 0;
   g_BiasConfirmed = false;
   g_BiasDangerChange = false;
   g_BiasChanged = false;
   g_BiasChangeCount = 0;
   g_BiasFurthestPrice = dayOpen;

   for(int i = 0; i < copied; i++)
   {
      double barHigh = MathMax(rates[i].high, dayOpen);
      double barLow  = MathMin(rates[i].low, dayOpen);
      g_BiasDayHigh = MathMax(g_BiasDayHigh, rates[i].high);
      g_BiasDayLow  = MathMin(g_BiasDayLow, rates[i].low);

      double upMove   = barHigh - dayOpen;
      double downMove = dayOpen - barLow;

      if(!g_BiasConfirmed)
      {
         bool bullHit = (upMove >= confirmDist);
         bool bearHit = (downMove >= confirmDist);

         if(bullHit || bearHit)
         {
            if(bullHit && bearHit)
            {
               g_GoldBiasDir = (rates[i].close >= dayOpen) ? 1 : -1;
               if(MathAbs(upMove - downMove) > _Point)
                  g_GoldBiasDir = (upMove > downMove) ? 1 : -1;
            }
            else
            {
               g_GoldBiasDir = bullHit ? 1 : -1;
            }

            g_BiasConfirmed = true;
            g_BiasFurthestPrice = (g_GoldBiasDir > 0) ? barHigh : barLow;
         }
      }
      else
      {
         if(g_GoldBiasDir > 0)
         {
            g_BiasFurthestPrice = MathMax(g_BiasFurthestPrice, rates[i].high);

            if(rates[i].low <= dayOpen + openRetestDist)
               g_BiasDangerChange = true;

            if(g_BiasDangerChange && rates[i].low < dayOpen)
            {
               g_GoldBiasDir = -1;
               g_BiasChanged = true;
               g_BiasChangeCount++;
               g_BiasDangerChange = false;
               g_BiasFurthestPrice = rates[i].low;
            }
         }
         else if(g_GoldBiasDir < 0)
         {
            g_BiasFurthestPrice = MathMin(g_BiasFurthestPrice, rates[i].low);

            if(rates[i].high >= dayOpen - openRetestDist)
               g_BiasDangerChange = true;

            if(g_BiasDangerChange && rates[i].high > dayOpen)
            {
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
   g_BiasDayLow  = MathMin(g_BiasDayLow, price);

   if(g_BiasConfirmed)
   {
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

   if(!g_BiasConfirmed)
   {
      g_PullbackLabel = "WAIT BIAS";
   }
   else if(g_PullbackUSD >= PullbackSafeMinUSD && g_PullbackUSD <= PullbackSafeMaxUSD)
   {
      g_PullbackLabel = (!RequirePullbackConfirm || g_PullbackConfirmed) ? "SAFE ENTRY" : "WAIT CONFIRM";
   }
   else if(g_PullbackUSD >= PullbackCautionMinUSD && g_PullbackUSD <= PullbackCautionMaxUSD)
   {
      g_PullbackLabel = "CAUTION EARLY";
   }
   else if(g_PullbackUSD > PullbackSafeMaxUSD)
   {
      g_PullbackLabel = "DEEP PULLBACK";
   }
   else
   {
      g_PullbackLabel = "WAIT";
   }
}

//=====================================================================
// Range / BOS / Imbalance state
//=====================================================================
void UpdateRangeState()
{
   MqlRates rates[];
   ArraySetAsSeries(rates, true);
   int copied = CopyRates(_Symbol, PERIOD_M15, 0, RangeBars, rates);
   if(copied < RangeBars)
      return;

   double highestHigh = rates[0].high;
   double lowestLow    = rates[0].low;

   for(int i = 1; i < copied; i++)
   {
      if(rates[i].high > highestHigh) highestHigh = rates[i].high;
      if(rates[i].low < lowestLow) lowestLow = rates[i].low;
   }

   g_RangeHigh = highestHigh;
   g_RangeLow  = lowestLow;

   double prevHigh = 0.0;
   double prevLow  = 999999999.0;

   int swingDepth = MathMin(BOSLookbackBars, copied - 1);
   for(int i = 1; i <= swingDepth; i++)
   {
      if(rates[i].high > prevHigh) prevHigh = rates[i].high;
      if(rates[i].low < prevLow) prevLow = rates[i].low;
   }

   g_LastSwingHigh = prevHigh;
   g_LastSwingLow  = prevLow;
   g_BOSBullLevel = g_LastSwingHigh + BOSBufferPoints * _Point;
   g_BOSBearLevel = g_LastSwingLow  - BOSBufferPoints * _Point;

   double bodyBull = 0.0;
   double bodyBear = 0.0;
   double rangeBull = 0.0;
   double rangeBear = 0.0;

   double currentRange = MathMax((rates[0].high - rates[0].low), 1e-6);

   if(rates[0].close > rates[0].open)
   {
      bodyBull = MathAbs(rates[0].close - rates[0].open);
      rangeBull = bodyBull / currentRange;
   }
   else
   {
      bodyBear = MathAbs(rates[0].open - rates[0].close);
      rangeBear = bodyBear / currentRange;
   }

   g_BullImbalance = rangeBull;
   g_BearImbalance = rangeBear;

   if(rates[0].close > rates[0].open && rates[0].close > rates[1].close)
      g_BullImbalance += 0.10;
   if(rates[0].close < rates[0].open && rates[0].close < rates[1].close)
      g_BearImbalance += 0.10;

   g_BullImbalance = MathMin(g_BullImbalance, 1.0);
   g_BearImbalance = MathMin(g_BearImbalance, 1.0);

   if(rates[0].close > g_RangeHigh - 3.0 * _Point)
      g_TrendBias = 1.0;
   else if(rates[0].close < g_RangeLow + 3.0 * _Point)
      g_TrendBias = -1.0;
   else
      g_TrendBias = 0.0;
}

//+------------------------------------------------------------------+
//| Bull BOS/imbalance setup, filtered by the daily gold bias         |
//+------------------------------------------------------------------+
bool CheckBullSetup(bool &isRetest)
{
   isRetest = false;

   if(g_RangeHigh <= g_RangeLow) return(false);
   if((g_RangeHigh - g_RangeLow) < MinRangeSizePoints * _Point) return(false);
   if(!IsSessionOpen()) return(false);
   if(!IsSpreadOk()) return(false);

   double closePrice = iClose(_Symbol, PERIOD_M15, 0);
   double openPrice   = iOpen(_Symbol, PERIOD_M15, 0);
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);

   bool rangeBreak = closePrice > g_RangeHigh - BOSBufferPoints * _Point;
   bool bosBull    = closePrice > g_LastSwingHigh + BOSBufferPoints * _Point;
   bool imbalance  = !RequireImbalance || (g_BullImbalance >= ImbalanceThreshold);

   if(RequireBullishClose)
      bosBull = bosBull && (closePrice > openPrice);

   if(!rangeBreak || !bosBull || !imbalance)
      return(false);

   // Decide whether this tick is a fresh breakout push or a retest pullback
   bool inRetestZone = (ask <= g_BOSBullLevel && ask >= g_RangeHigh - RetestTolerancePoints * _Point);

   bool breakoutSignal = AllowBreakoutEntries && !inRetestZone && ask > g_BOSBullLevel;
   bool retestSignal   = AllowRetestEntries && inRetestZone;

   if(!breakoutSignal && !retestSignal)
      return(false);

   isRetest = retestSignal;

   // --- Gold bias / pullback filters ---
   if(RequireBiasAlignment && g_BiasConfirmed && g_GoldBiasDir < 0)
      return(false); // breakout opposes the confirmed daily bias

   if(BlockOnBiasDangerZone && g_BiasDangerChange)
      return(false); // price is retesting the day open, wait for it to resolve

   if(MaxBiasChangesPerDay > 0 && g_BiasChangeCount >= MaxBiasChangesPerDay)
      return(false); // too many bias flips today, choppy conditions

   if(RequirePullbackConfirm && g_BiasConfirmed && g_GoldBiasDir > 0 && !HasPullbackConfirmation(1))
      return(false);

   return(true);
}

//+------------------------------------------------------------------+
//| Bear BOS/imbalance setup, filtered by the daily gold bias         |
//+------------------------------------------------------------------+
bool CheckBearSetup(bool &isRetest)
{
   isRetest = false;

   if(g_RangeHigh <= g_RangeLow) return(false);
   if((g_RangeHigh - g_RangeLow) < MinRangeSizePoints * _Point) return(false);
   if(!IsSessionOpen()) return(false);
   if(!IsSpreadOk()) return(false);

   double closePrice = iClose(_Symbol, PERIOD_M15, 0);
   double openPrice   = iOpen(_Symbol, PERIOD_M15, 0);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);

   bool rangeBreak = closePrice < g_RangeLow + BOSBufferPoints * _Point;
   bool bosBear    = closePrice < g_LastSwingLow - BOSBufferPoints * _Point;
   bool imbalance  = !RequireImbalance || (g_BearImbalance >= ImbalanceThreshold);

   if(RequireBullishClose)
      bosBear = bosBear && (closePrice < openPrice);

   if(!rangeBreak || !bosBear || !imbalance)
      return(false);

   bool inRetestZone = (bid >= g_BOSBearLevel && bid <= g_RangeLow + RetestTolerancePoints * _Point);

   bool breakoutSignal = AllowBreakoutEntries && !inRetestZone && bid < g_BOSBearLevel;
   bool retestSignal   = AllowRetestEntries && inRetestZone;

   if(!breakoutSignal && !retestSignal)
      return(false);

   isRetest = retestSignal;

   // --- Gold bias / pullback filters ---
   if(RequireBiasAlignment && g_BiasConfirmed && g_GoldBiasDir > 0)
      return(false); // breakout opposes the confirmed daily bias

   if(BlockOnBiasDangerZone && g_BiasDangerChange)
      return(false);

   if(MaxBiasChangesPerDay > 0 && g_BiasChangeCount >= MaxBiasChangesPerDay)
      return(false);

   if(RequirePullbackConfirm && g_BiasConfirmed && g_GoldBiasDir < 0 && !HasPullbackConfirmation(-1))
      return(false);

   return(true);
}

double CalculateLotSize(double entry, double stopLoss)
{
   if(stopLoss <= 0.0) return(0.01);

   double balance = AccountInfoDouble(ACCOUNT_BALANCE);
   double riskMoney = balance * RiskPercent / 100.0;
   double slDistancePoints = MathAbs(entry - stopLoss) / _Point;
   double valuePerPoint = 100.0; // approx for XAUUSD
   double lot = riskMoney / (MathMax(slDistancePoints, 1.0) * valuePerPoint);
   lot = MathMax(0.01, lot);
   lot = MathMin(lot, MaxLot);

   return(lot);
}

void PlaceLongTrade(bool isRetest)
{
   if(CountDirectionPositions(1) >= MaxPositions) return;

   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double atr = GetATRValue(14, PERIOD_M15);

   // Retests can use a tighter stop just under the range boundary; breakouts need ATR room
   double stopLoss = isRetest
                      ? (g_RangeHigh - RetestTolerancePoints * _Point - 0.3 * atr)
                      : (g_RangeLow - 0.5 * atr);
   double takeProfit = ask + MathAbs(ask - stopLoss) * TP_RR;
   double lot = CalculateLotSize(ask, stopLoss);

   g_LongSetupPrice = ask;
   trade.SetExpertMagicNumber(g_TradeMagic);
   trade.SetDeviationInPoints(SlippagePoints);
   string tag = isRetest ? "Gold BOS Retest Long" : "Gold BOS Breakout Long";
   bool ok = trade.Buy(lot, _Symbol, ask, stopLoss, takeProfit, tag);
   if(ok)
      Print("BUY (", tag, "): Bias=", g_BiasLabel, " Pullback=", g_PullbackLabel,
            " Entry=", ask, " SL=", stopLoss, " TP=", takeProfit);
}

void PlaceShortTrade(bool isRetest)
{
   if(CountDirectionPositions(-1) >= MaxPositions) return;

   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double atr = GetATRValue(14, PERIOD_M15);

   double stopLoss = isRetest
                      ? (g_RangeLow + RetestTolerancePoints * _Point + 0.3 * atr)
                      : (g_RangeHigh + 0.5 * atr);
   double takeProfit = bid - MathAbs(stopLoss - bid) * TP_RR;
   double lot = CalculateLotSize(bid, stopLoss);

   g_ShortSetupPrice = bid;
   trade.SetExpertMagicNumber(g_TradeMagic);
   trade.SetDeviationInPoints(SlippagePoints);
   string tag = isRetest ? "Gold BOS Retest Short" : "Gold BOS Breakout Short";
   bool ok = trade.Sell(lot, _Symbol, bid, stopLoss, takeProfit, tag);
   if(ok)
      Print("SELL (", tag, "): Bias=", g_BiasLabel, " Pullback=", g_PullbackLabel,
            " Entry=", bid, " SL=", stopLoss, " TP=", takeProfit);
}

//=====================================================================
// Dashboard (two-column, same style as the NaiveBayes Gold Bias EA)
//=====================================================================

//+------------------------------------------------------------------+
//| Dashboard helper — create/update a single text label             |
//+------------------------------------------------------------------+
void DashLine(string suffix, string text,
              int baseX, int baseY, int row, int lineH,
              int corner, color clr, int fontSize)
{
   string name = g_DashPrefix + suffix;
   int yPos = baseY + row * lineH;
   if(ObjectFind(0, name) < 0)
      ObjectCreate(0, name, OBJ_LABEL, 0, 0, 0);
   ObjectSetInteger(0, name, OBJPROP_CORNER,     corner);
   ObjectSetInteger(0, name, OBJPROP_XDISTANCE,  baseX);
   ObjectSetInteger(0, name, OBJPROP_YDISTANCE,  yPos);
   ObjectSetString (0, name, OBJPROP_TEXT,       text);
   ObjectSetString (0, name, OBJPROP_FONT,       "Courier New");
   ObjectSetInteger(0, name, OBJPROP_FONTSIZE,   fontSize);
   ObjectSetInteger(0, name, OBJPROP_COLOR,      clr);
   ObjectSetInteger(0, name, OBJPROP_SELECTABLE, true);
   ObjectSetInteger(0, name, OBJPROP_SELECTED,   false);
   ObjectSetInteger(0, name, OBJPROP_BACK,       false);
   ObjectSetInteger(0, name, OBJPROP_ZORDER,     1);
}

//+------------------------------------------------------------------+
//| Create a background panel rectangle                              |
//+------------------------------------------------------------------+
void CreatePanel(string name, int x, int y, int w, int h, int corner, color bgClr, color borderClr)
{
   if(ObjectFind(0, name) < 0)
   {
      ObjectCreate(0, name, OBJ_RECTANGLE_LABEL, 0, 0, 0);
      ObjectSetInteger(0, name, OBJPROP_CORNER,     corner);
      ObjectSetInteger(0, name, OBJPROP_XDISTANCE,  x);
      ObjectSetInteger(0, name, OBJPROP_YDISTANCE,  y);
      ObjectSetInteger(0, name, OBJPROP_XSIZE,       w);
      ObjectSetInteger(0, name, OBJPROP_YSIZE,       h);
      ObjectSetInteger(0, name, OBJPROP_BGCOLOR,     bgClr);
      ObjectSetInteger(0, name, OBJPROP_BORDER_TYPE, BORDER_FLAT);
      ObjectSetInteger(0, name, OBJPROP_COLOR,        borderClr);
      ObjectSetInteger(0, name, OBJPROP_BACK,         false);
      ObjectSetInteger(0, name, OBJPROP_ZORDER,       0);
      ObjectSetInteger(0, name, OBJPROP_SELECTABLE,   false);
   }
   else
   {
      // keep it in sync if the panel already exists and just needs a resize
      ObjectSetInteger(0, name, OBJPROP_YSIZE, h);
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

   // Background panels (heights get resized below once row counts are known)
   CreatePanel(g_DashPrefix + "BG_L", MathMax(0, cx - 5), MathMax(0, cy - 5), 405, 400, corner, C'8,12,28', C'60,80,120');
   CreatePanel(g_DashPrefix + "BG_R", MathMax(0, rx - 5), MathMax(0, cy - 5), 405, 400, corner, C'8,12,28', C'60,80,120');

   // ==================================================================
   //  LEFT COLUMN — Range / BOS / Imbalance
   // ==================================================================
   int row = 0;

   DashLine("00_title", "[ GOLD RANGE BOS IMBALANCE v2 ]", cx, cy, row, lh, corner, clrWhite, 12); row++;
   DashLine("00b_sym",  _Symbol + "  |  M15",               cx, cy, row, lh, corner, clrCyan,  11); row++;
   row++;

   // Signal state
   string sigText = "WAITING";
   color  sigClr  = clrGray;
   if(g_LongReady)  { sigText = "LONG READY "  + (g_LongIsRetest  ? "(retest)"  : "(breakout)"); sigClr = clrLime; }
   if(g_ShortReady) { sigText = "SHORT READY " + (g_ShortIsRetest ? "(retest)"  : "(breakout)"); sigClr = clrRed;  }
   DashLine("01_sig",  "Signal  : " + sigText, cx, cy, row, lh, corner, sigClr, 11); row++;
   row++;

   DashLine("02_hdr", "-- Range / Structure --", cx, cy, row, lh, corner, clrDodgerBlue, 9); row++;
   DashLine("02a_rh", "  Range High : " + DoubleToString(g_RangeHigh, _Digits), cx, cy, row, lh, corner, clrSilver, 9); row++;
   DashLine("02b_rl", "  Range Low  : " + DoubleToString(g_RangeLow, _Digits),  cx, cy, row, lh, corner, clrSilver, 9); row++;
   double rangeSizePts = (g_RangeHigh > g_RangeLow) ? (g_RangeHigh - g_RangeLow) / _Point : 0;
   color  rngClr = (rangeSizePts >= MinRangeSizePoints) ? clrLime : clrOrange;
   DashLine("02c_rs", "  Range Size : " + DoubleToString(rangeSizePts, 0) + "p  (min " +
            DoubleToString(MinRangeSizePoints, 0) + "p)", cx, cy, row, lh, corner, rngClr, 9); row++;
   DashLine("02d_sh", "  Swing High : " + DoubleToString(g_LastSwingHigh, _Digits), cx, cy, row, lh, corner, clrSilver, 9); row++;
   DashLine("02e_sl", "  Swing Low  : " + DoubleToString(g_LastSwingLow, _Digits),  cx, cy, row, lh, corner, clrSilver, 9); row++;
   DashLine("02f_bb", "  BOS Bull @ : " + DoubleToString(g_BOSBullLevel, _Digits), cx, cy, row, lh, corner, clrLime, 9); row++;
   DashLine("02g_bb", "  BOS Bear @ : " + DoubleToString(g_BOSBearLevel, _Digits), cx, cy, row, lh, corner, clrTomato, 9); row++;
   row++;

   DashLine("03_hdr", "-- Imbalance --", cx, cy, row, lh, corner, clrDodgerBlue, 9); row++;
   color biClr = (g_BullImbalance >= ImbalanceThreshold) ? clrLime : clrSilver;
   color beClr = (g_BearImbalance >= ImbalanceThreshold) ? clrRed  : clrSilver;
   DashLine("03a_bi", "  Bull Imb : " + DoubleToString(g_BullImbalance, 3) +
            (g_BullImbalance >= ImbalanceThreshold ? "  >= thresh" : ""), cx, cy, row, lh, corner, biClr, 9); row++;
   DashLine("03b_be", "  Bear Imb : " + DoubleToString(g_BearImbalance, 3) +
            (g_BearImbalance >= ImbalanceThreshold ? "  >= thresh" : ""), cx, cy, row, lh, corner, beClr, 9); row++;
   row++;

   DashLine("04_hdr", "-- Filters --", cx, cy, row, lh, corner, clrDodgerBlue, 9); row++;
   color sessClr = IsSessionOpen() ? clrLime : clrOrange;
   DashLine("04a_ses", "  Session : " + string(IsSessionOpen() ? "OPEN" : "CLOSED"), cx, cy, row, lh, corner, sessClr, 9); row++;
   color spClr = IsSpreadOk() ? clrLime : clrOrange;
   long  spPts = SymbolInfoInteger(_Symbol, SYMBOL_SPREAD);
   DashLine("04b_spr", "  Spread  : " + IntegerToString((int)spPts) + "p (max " +
            DoubleToString(MaxSpreadPoints, 0) + "p)", cx, cy, row, lh, corner, spClr, 9); row++;
   DashLine("04c_ent", "  Entries : " + string(AllowBreakoutEntries ? "Breakout " : "") +
            string(AllowRetestEntries ? "Retest" : ""), cx, cy, row, lh, corner, clrAqua, 9); row++;
   row++;

   // Resize left panel to fit content
   int leftHeight = row * lh + 10;
   ObjectSetInteger(0, g_DashPrefix + "BG_L", OBJPROP_YSIZE, leftHeight);

   // ==================================================================
   //  RIGHT COLUMN — Trade + Gold Bias / Pullback + Account
   // ==================================================================
   int rowR = 0;

   DashLine("R_title", "[ TRADE & GOLD BIAS ]", rx, cy, rowR, lh, corner, clrWhite, 12); rowR++;
   rowR++;

   // --- Open trade info ---
   if(g_TradeOpen)
   {
      string dirStr = (g_TradeDir == 1) ? "[BUY]" : "[SELL]";
      color  dirClr = (g_TradeDir == 1) ? clrLime  : clrTomato;
      string pnlStr = (g_TradePnL >= 0 ? "+$" : "-$") + DoubleToString(MathAbs(g_TradePnL), 2);

      DashLine("R_trade", dirStr + "  " + DoubleToString(g_TradeLot, 2) + " lots   Net: " + pnlStr,
               rx, cy, rowR, lh, corner, dirClr, 11); rowR++;
      DashLine("R_entry", "  Entry : " + DoubleToString(g_TradeEntry, _Digits), rx, cy, rowR, lh, corner, clrWhite, 10); rowR++;
      DashLine("R_sl",    "  SL    : " + DoubleToString(g_TradeSL, _Digits),    rx, cy, rowR, lh, corner, clrTomato, 10); rowR++;
      DashLine("R_tp",    "  TP    : " + DoubleToString(g_TradeTP, _Digits),    rx, cy, rowR, lh, corner, clrLime, 10); rowR++;
   }
   else
   {
      DashLine("R_trade", "Trade  : NONE", rx, cy, rowR, lh, corner, clrGray, 11); rowR++;
      DashLine("R_entry", "",              rx, cy, rowR, lh, corner, clrGray, 10); rowR++;
      DashLine("R_sl",    "",              rx, cy, rowR, lh, corner, clrGray, 10); rowR++;
      DashLine("R_tp",    "",              rx, cy, rowR, lh, corner, clrGray, 10); rowR++;
   }
   rowR++;

   // --- Gold Bias / Pullback ---
   DashLine("R_bhdr", "-- Gold Bias / Pullback --", rx, cy, rowR, lh, corner, clrDodgerBlue, 9); rowR++;
   color biasClr = (g_GoldBiasDir > 0) ? clrLime : (g_GoldBiasDir < 0) ? clrTomato : clrDimGray;
   DashLine("R_bias", "  Bias    : " + g_BiasLabel + "  Move $" + DoubleToString(g_BiasMoveUSD, 1),
            rx, cy, rowR, lh, corner, biasClr, 9); rowR++;

   color changeClr = g_BiasChanged ? clrMagenta : (g_BiasDangerChange ? clrGold : clrSilver);
   DashLine("R_chg", "  Change  : " + g_BiasChangeLabel + " (x" + IntegerToString(g_BiasChangeCount) + ")",
            rx, cy, rowR, lh, corner, changeClr, 9); rowR++;

   color pbClr = (g_PullbackLabel == "SAFE ENTRY") ? clrLime :
                 (g_PullbackLabel == "CAUTION EARLY") ? clrGold :
                 (g_PullbackLabel == "WAIT CONFIRM") ? clrOrange :
                 (g_PullbackLabel == "DEEP PULLBACK") ? clrTomato : clrSilver;
   DashLine("R_pb", "  Pullback: $" + DoubleToString(g_PullbackUSD, 1) + "  " + g_PullbackLabel,
            rx, cy, rowR, lh, corner, pbClr, 9); rowR++;

   DashLine("R_ext", "  Extreme : " + DoubleToString(g_BiasFurthestPrice, _Digits) +
            "  $" + DoubleToString(g_BiasFurthestUSD, 1), rx, cy, rowR, lh, corner, clrSilver, 9); rowR++;
   DashLine("R_hl",  "  Day H/L : " + DoubleToString(g_BiasDayHigh, _Digits) + " / " +
            DoubleToString(g_BiasDayLow, _Digits), rx, cy, rowR, lh, corner, clrSilver, 9); rowR++;

   string gateReason = "";
   if(RequireBiasAlignment && g_BiasConfirmed)
      gateReason = "Aligned dir only";
   color gateClr = clrAqua;
   if(g_BiasDangerChange && BlockOnBiasDangerZone) { gateReason = "BLOCKED: danger zone"; gateClr = clrOrange; }
   if(MaxBiasChangesPerDay > 0 && g_BiasChangeCount >= MaxBiasChangesPerDay) { gateReason = "BLOCKED: max flips"; gateClr = clrRed; }
   DashLine("R_gate", "  Gate    : " + gateReason, rx, cy, rowR, lh, corner, gateClr, 9); rowR++;
   rowR++;

   // --- Account ---
   DashLine("R_ahdr", "-- Account --", rx, cy, rowR, lh, corner, clrDodgerBlue, 9); rowR++;
   double bal = AccountInfoDouble(ACCOUNT_BALANCE);
   double eq  = AccountInfoDouble(ACCOUNT_EQUITY);
   double dd  = (bal > 0) ? ((bal - eq) / bal) * 100.0 : 0;
   DashLine("R_bal", "  Balance  : $" + DoubleToString(bal, 2), rx, cy, rowR, lh, corner, clrWhite, 9); rowR++;
   DashLine("R_eq",  "  Equity   : $" + DoubleToString(eq, 2),  rx, cy, rowR, lh, corner, clrWhite, 9); rowR++;
   color ddClr = (dd > 3.0) ? clrRed : (dd > 1.0) ? clrOrange : clrLime;
   DashLine("R_dd",  "  Drawdown : " + DoubleToString(dd, 1) + "%", rx, cy, rowR, lh, corner, ddClr, 9); rowR++;
   rowR++;

   // --- Market ---
   DashLine("R_mhdr", "-- Market --", rx, cy, rowR, lh, corner, clrDodgerBlue, 9); rowR++;
   double atrPts = GetATRValue(14, PERIOD_M15) / _Point;
   DashLine("R_mkt", "  Spread : " + IntegerToString((int)spPts) + "p   ATR14 : " +
            DoubleToString(atrPts, 0) + "p", rx, cy, rowR, lh, corner, clrSilver, 9); rowR++;

   // Resize right panel to fit content
   int rightHeight = rowR * lh + 10;
   ObjectSetInteger(0, g_DashPrefix + "BG_R", OBJPROP_YSIZE, rightHeight);

   ChartRedraw(0);
}

//+------------------------------------------------------------------+
//| Remove all dashboard objects                                     |
//+------------------------------------------------------------------+
void CleanupDashboard()
{
   ObjectsDeleteAll(0, g_DashPrefix, -1, -1);
   ChartRedraw(0);
}

//=====================================================================
// Expert lifecycle
//=====================================================================
int OnInit()
{
   if(!IsGoldSymbol())
   {
      Print("This EA is designed specifically for XAUUSD / GOLD.");
      return(INIT_FAILED);
   }

   g_PipFactor = _Point * 10.0;

   h_RSI    = iRSI(_Symbol, PERIOD_M15, 14, PRICE_CLOSE);
   h_MAFast = iMA (_Symbol, PERIOD_M15, 10, 0, MODE_SMA, PRICE_CLOSE);
   h_MASlow = iMA (_Symbol, PERIOD_M15, 30, 0, MODE_SMA, PRICE_CLOSE);

   if(h_RSI == INVALID_HANDLE || h_MAFast == INVALID_HANDLE || h_MASlow == INVALID_HANDLE)
   {
      Print("Failed to create RSI/MA handles for pullback confirmation.");
      return(INIT_FAILED);
   }

   trade.SetExpertMagicNumber(g_TradeMagic);
   trade.SetDeviationInPoints(SlippagePoints);
   g_LastBarTime = 0;

   UpdateGoldBiasPullback();
   CheckOpenPosition();
   UpdateDashboard();

   Print("Gold Range BOS Imbalance EA v2 initialized on ", _Symbol);
   return(INIT_SUCCEEDED);
}

void OnDeinit(const int reason)
{
   CleanupDashboard();

   if(h_RSI    != INVALID_HANDLE) IndicatorRelease(h_RSI);
   if(h_MAFast != INVALID_HANDLE) IndicatorRelease(h_MAFast);
   if(h_MASlow != INVALID_HANDLE) IndicatorRelease(h_MASlow);
}

void OnTick()
{
   if(!IsGoldSymbol()) return;

   datetime currentBar = iTime(_Symbol, PERIOD_M15, 0);
   if(currentBar != g_LastBarTime)
   {
      g_LastBarTime = (int)currentBar;
      UpdateRangeState();
   }

   RefreshBiasIndicators();
   UpdateGoldBiasPullback();
   CheckOpenPosition();

   g_LongReady  = CheckBullSetup(g_LongIsRetest);
   g_ShortReady = CheckBearSetup(g_ShortIsRetest);

   // A tick can only qualify for one side at a time; check long first, then short
   if(g_LongReady && CountDirectionPositions(1) == 0)
      PlaceLongTrade(g_LongIsRetest);
   else if(g_ShortReady && CountDirectionPositions(-1) == 0)
      PlaceShortTrade(g_ShortIsRetest);

   UpdateDashboard();
}