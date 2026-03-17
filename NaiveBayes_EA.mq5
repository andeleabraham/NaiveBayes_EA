//+------------------------------------------------------------------+
//| Naive Bayes Trading EA with Historical Training + Risk Management|
//+------------------------------------------------------------------+
#property strict

// Classes
enum TradeClass { BUY=0, SELL=1, HOLD=2 };
int numClasses = 3;

// Feature bins (discretized RSI and MA crossover)
#define NUM_FEATURES 2
#define RSI_LOW 0
#define RSI_HIGH 1
#define MA_BULLISH 0
#define MA_BEARISH 1

// Prior probabilities
double prior[3];

// Likelihoods: likelihood[class][featureIndex][featureValue]
double likelihood[3][NUM_FEATURES][2];

// Training dataset
int features[][NUM_FEATURES];
int labels[];
int sampleCount = 0;

// Risk management parameters
double RiskPerTrade   = 0.02;   // 2% of account balance
double StopLossPips   = 50;     // Stop-loss in pips
double TakeProfitPips = 100;    // Take-profit in pips
int LookbackCandles   = 300;    // Training dataset size
int Lookahead         = 5;      // Predict price movement 5 candles ahead

//+------------------------------------------------------------------+
//| Build training dataset from history                              |
//+------------------------------------------------------------------+
void BuildTrainingData(int lookback, int lookahead)
{
   ArrayResize(features, lookback);
   ArrayResize(labels, lookback);

   for(int i=lookback; i>=lookahead; i--) {
      double rsi = iRSI(NULL,0,14,PRICE_CLOSE,i);
      int rsiBin = (rsi < 30 ? RSI_LOW : RSI_HIGH);

      double maFast = iMA(NULL,0,10,0,MODE_SMA,PRICE_CLOSE,i);
      double maSlow = iMA(NULL,0,30,0,MODE_SMA,PRICE_CLOSE,i);
      int maBin = (maFast > maSlow ? MA_BULLISH : MA_BEARISH);

      features[lookback-i][0] = rsiBin;
      features[lookback-i][1] = maBin;

      // Label based on lookahead horizon
      double futureClose = iClose(NULL,0,i-lookahead);
      double currentClose = iClose(NULL,0,i);
      if(futureClose > currentClose) labels[lookback-i] = BUY;
      else if(futureClose < currentClose) labels[lookback-i] = SELL;
      else labels[lookback-i] = HOLD;
   }
   sampleCount = lookback - lookahead;
}

//+------------------------------------------------------------------+
//| Train Naive Bayes                                                |
//+------------------------------------------------------------------+
void TrainNaiveBayes()
{
   int classCounts[3] = {0,0,0};
   int featureCounts[3][NUM_FEATURES][2] = {0};

   for(int i=0; i<sampleCount; i++) {
      int cls = labels[i];
      classCounts[cls]++;
      for(int j=0; j<NUM_FEATURES; j++) {
         featureCounts[cls][j][features[i][j]]++;
      }
   }

   for(int cls=0; cls<numClasses; cls++) {
      prior[cls] = (double)classCounts[cls] / sampleCount;
   }

   for(int cls=0; cls<numClasses; cls++) {
      for(int j=0; j<NUM_FEATURES; j++) {
         for(int v=0; v<2; v++) {
            likelihood[cls][j][v] = 
               (featureCounts[cls][j][v] + 1.0) / (classCounts[cls] + 2.0);
         }
      }
   }
}

//+------------------------------------------------------------------+
//| Predict class given features                                     |
//+------------------------------------------------------------------+
int PredictNaiveBayes(int inputFeatures[NUM_FEATURES])
{
   double maxProb = -1;
   int bestClass = -1;

   for(int cls=0; cls<numClasses; cls++) {
      double prob = prior[cls];
      for(int j=0; j<NUM_FEATURES; j++) {
         prob *= likelihood[cls][j][inputFeatures[j]];
      }
      if(prob > maxProb) {
         maxProb = prob;
         bestClass = cls;
      }
   }
   return bestClass;
}

//+------------------------------------------------------------------+
//| Get trading features from indicators                             |
//+------------------------------------------------------------------+
void GetFeatures(int outFeatures[NUM_FEATURES])
{
   double rsi = iRSI(NULL,0,14,PRICE_CLOSE,0);
   outFeatures[0] = (rsi < 30 ? RSI_LOW : RSI_HIGH);

   double maFast = iMA(NULL,0,10,0,MODE_SMA,PRICE_CLOSE,0);
   double maSlow = iMA(NULL,0,30,0,MODE_SMA,PRICE_CLOSE,0);
   outFeatures[1] = (maFast > maSlow ? MA_BULLISH : MA_BEARISH);
}

//+------------------------------------------------------------------+
//| Calculate lot size based on risk                                 |
//+------------------------------------------------------------------+
double CalculateLotSize()
{
   double balance = AccountBalance();
   double riskAmount = balance * RiskPerTrade;

   double tickValue = MarketInfo(Symbol(),MODE_TICKVALUE);
   double lotSize = riskAmount / (StopLossPips * tickValue);

   double minLot = MarketInfo(Symbol(),MODE_MINLOT);
   double maxLot = MarketInfo(Symbol(),MODE_MAXLOT);
   double lotStep = MarketInfo(Symbol(),MODE_LOTSTEP);

   lotSize = MathMax(minLot, MathMin(maxLot, lotSize));
   lotSize = NormalizeDouble(lotSize,2);

   return lotSize;
}

//+------------------------------------------------------------------+
//| Execute trade decision                                           |
//+------------------------------------------------------------------+
void ExecuteDecision(int decision)
{
   double lotSize = CalculateLotSize();
   double sl, tp;

   if(decision == BUY) {
      if(PositionSelect(Symbol())==false) {
         sl = Bid - StopLossPips * Point;
         tp = Bid + TakeProfitPips * Point;
         OrderSend(Symbol(),OP_BUY,lotSize,Ask,3,sl,tp,"NaiveBayes BUY",0,0,clrGreen);
      }
   }
   else if(decision == SELL) {
      if(PositionSelect(Symbol())==false) {
         sl = Ask + StopLossPips * Point;
         tp = Ask - TakeProfitPips * Point;
         OrderSend(Symbol(),OP_SELL,lotSize,Bid,3,sl,tp,"NaiveBayes SELL",0,0,clrRed);
      }
   }
   else {
      // HOLD → do nothing
   }
}

//+------------------------------------------------------------------+
//| Expert initialization                                            |
//+------------------------------------------------------------------+
int OnInit()
{
   BuildTrainingData(LookbackCandles, Lookahead);
   TrainNaiveBayes();
   return(INIT_SUCCEEDED);
}

//+------------------------------------------------------------------+
//| Expert tick                                                      |
//+------------------------------------------------------------------+
void OnTick()
{
   int inputFeatures[NUM_FEATURES];
   GetFeatures(inputFeatures);

   int prediction = PredictNaiveBayes(inputFeatures);
   ExecuteDecision(prediction);
}
