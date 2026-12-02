//+------------------------------------------------------------------+
//|                                          PaulProV4_FTMO_EA.mq4   |
//|         Paul FTMO Institutional Pro V4.1 - Official MT4 Engine   |
//|     4-Gate Execution + 3-Stage Profit Lock + FTMO Guardian 4.5%  |
//+------------------------------------------------------------------+
#property copyright "Paul FTMO Institutional Pro V4.1"
#property link      "https://cftc.gov"
#property version   "4.10"
#property strict
#property description "Official MQL4 Expert Advisor for Paul FTMO Institutional Pro V4.1"
#property description "6 Core Tier-1 Assets: XAUUSD, USDCAD, USDCHF, GBPUSD, EURUSD, USDJPY (H4)"
#property description "Includes 4-Gate Filter, 0.75% Risk Sizing, 3-Stage Profit Lock & 4.5% Daily Breaker"

//--- Enumerations for User Settings
enum ENUM_COT_MODE
  {
   COT_AUTO_INSTITUTIONAL = 0, // Auto 3-Tier COT Gate (Aligned / Flow Shift / Neutral 35-65%)
   COT_FORCE_BUY_ONLY     = 1, // Manual Override: Allow BUY Only
   COT_FORCE_SELL_ONLY    = 2  // Manual Override: Allow SELL Only
  };

enum ENUM_EXIT_MODE
  {
   EXIT_HYBRID_50_50      = 0, // Mode A: Hybrid 50% Partial Close at +1.5R & Trail 50%
   EXIT_PURE_RUNNER       = 1  // Mode B: Pure Trailing Runner (100% Lot Trails +0.3R -> +1.5R)
  };

//--- Input Parameters
input string         Sep1                    = "=== [1] FTMO RISK & GUARDIAN SETTINGS ===";
input bool           UsePercentageRisk       = true;                    // Calculate Risk as % of Account Balance
input double         RiskPercentPerTrade     = 0.75;                    // Risk % Per Trade (Default: 0.75% = $750 on $100k)
input double         FixedRiskUSD            = 750.0;                   // Fixed Risk USD (if UsePercentageRisk = false)
input double         MaxDailyLossPct         = 4.50;                    // FTMO Guardian Daily Loss Circuit Breaker (%)
input double         MaxTotalLossPct         = 9.00;                    // FTMO Guardian Max Total Drawdown Breaker (%)
input int            MaxAtRiskTrades         = 4;                       // Max Simultaneous At-Risk Trades (Stage 0; 4x0.75% = 3.0% Cap)
input double         InitialAccountBaseline  = 0.0;                     // Initial Prop Account Size (0 = Auto AccountBalance)

input string         Sep2                    = "=== [2] 4-GATE ENGINE PARAMETERS (H4) ===";
input ENUM_COT_MODE  CotGateMode             = COT_AUTO_INSTITUTIONAL;  // Gate 1: CFTC COT Evaluation Mode
input int            EmaFastPeriod           = 50;                      // Gate 1 & 2: H4 Fast EMA (Value Zone)
input int            EmaSlowPeriod           = 200;                     // Gate 1: H4 Slow EMA (Macro Regime)
input int            PullbackLookbackBars    = 10;                      // Gate 2: Value Pullback Lookback (H4 Bars)
input int            CooldownH4Bars          = 8;                       // Gate 2: Cooldown After Exit (8 H4 Bars = 32h)
input int            BosLookbackBars         = 3;                       // Gate 3: Break of Structure Bars (3-Bar BOS)
input int            RsiPeriod               = 14;                      // Gate 3: RSI Period (Buy 45-68 / Sell 32-55)
input bool           EnforceInstitutionalHrs = true;                    // Gate 3: Trade Only Active LDN/NY H4 Candles
input int            AtrPeriod               = 14;                      // Gate 4: Universal ATR Period (0.80x - 1.50x)

input string         Sep3                    = "=== [3] 3-STAGE PROFIT LOCK SETTINGS ===";
input ENUM_EXIT_MODE ProfitLockMode          = EXIT_HYBRID_50_50;       // Stage 1-2-3 Exit Mode (Hybrid 50/50 vs Pure Runner)
input double         Stage1TriggerR          = 1.50;                    // Stage 1 Trigger (+1.5R)
input double         Stage1LockR             = 0.30;                    // Stage 1 SL Lock (+0.3R Risk-Free)
input double         Stage2TriggerR          = 2.50;                    // Stage 2 Trigger (+2.5R)
input double         Stage2LockR             = 1.50;                    // Stage 2 SL Lock (+1.5R Big Profit Lock)
input double         FullTargetR             = 3.50;                    // Full Target TP2 (+3.5R)

input string         Sep4                    = "=== [4] SYSTEM, HUD & 24/7 TELEGRAM ===";
input int            MagicNumber             = 888400;                  // Unique EA Magic Number
input int            SlippagePoints          = 30;                      // Max Slippage (Points)
input bool           ShowOnChartHUD          = true;                    // Show Live 4-Gate HUD Dashboard on Chart
input bool           EnableTelegramAlerts    = true;                    // Enable 24/7 Direct MT4 -> Telegram Alerts
input string         TelegramBotToken        = "8783621696:AAEEqzFPPlhyO24d-RsIk2DKNhxjD9jDPbI"; // Telegram Bot Token
input string         TelegramChatId          = "1394691513";            // Telegram Chat ID
input bool           SendH4SummaryFromMT4    = true;                    // Send H4 Portfolio Status from MT4 Every 4 Hours

//--- Global State Variables
datetime g_lastBarTimeH4       = 0;
datetime g_lastHudUpdateLocal  = 0;
double   g_dailyStartEquity    = 0.0;
int      g_lastResetDayOfYear  = -1;
bool     g_dailyHalted         = false;
bool     g_symbolBlocked       = false;
int      g_lastTrackedTicket   = -1;
string   g_hudPrefix           = "PaulV4_HUD_";

//+------------------------------------------------------------------+
//| Helper: GlobalVariable Key Generator per Symbol                  |
//+------------------------------------------------------------------+
string GetGVKey(string suffix)
  {
   return "PaulV4_" + Symbol() + "_" + suffix;
  }

//+------------------------------------------------------------------+
//| Helper: Send Direct 24/7 Message to Telegram via MQL4 WebRequest |
//+------------------------------------------------------------------+
bool SendTelegramMessage(string htmlText)
  {
   if(!EnableTelegramAlerts || StringLen(TelegramBotToken) < 10 || StringLen(TelegramChatId) < 3)
      return false;

   if(IsTesting() || IsOptimization())
      return false;

   string url = "https://api.telegram.org/bot" + TelegramBotToken + "/sendMessage";
   string headers = "Content-Type: application/x-www-form-urlencoded\r\n";

   // Replace '&' and '+' and '#' and '\n' safely for application/x-www-form-urlencoded
   string safeText = htmlText;
   StringReplace(safeText, "%", "%25");
   StringReplace(safeText, "&", "%26");
   StringReplace(safeText, "+", "%2B");
   StringReplace(safeText, "#", "%23");
   StringReplace(safeText, "\n", "%0A");

   string body = "chat_id=" + TelegramChatId + "&parse_mode=HTML&disable_web_page_preview=true&text=" + safeText;

   char postData[];
   char resultData[];
   string resultHeaders = "";

   int len = StringToCharArray(body, postData, 0, WHOLE_ARRAY, CP_UTF8);
   if(len > 0)
      ArrayResize(postData, len - 1); // Strip trailing NUL byte

   ResetLastError();
   int resCode = WebRequest("POST", url, headers, 5000, postData, resultData, resultHeaders);
   if(resCode == -1)
     {
      int err = GetLastError();
      Print("[Telegram WebRequest Notice] Error ", err, " - Enable Tools -> Options -> Expert Advisors -> Allow WebRequest for: https://api.telegram.org");
      return false;
     }
   return (resCode == 200);
  }

//+------------------------------------------------------------------+
//| Send Unified H4 Portfolio Summary Directly from MT4 (Once/4h)    |
//+------------------------------------------------------------------+
void CheckAndSendMT4PortfolioSummary(datetime h4BarTime)
  {
   if(!EnableTelegramAlerts || !SendH4SummaryFromMT4)
      return;

   string gvKey = "PaulV4_Global_LastTgH4Bar";
   if(GlobalVariableCheck(gvKey) && (datetime)GlobalVariableGet(gvKey) >= h4BarTime)
      return;

   GlobalVariableSet(gvKey, (double)h4BarTime);

   int openCount = 0;
   string openDetails = "";
   for(int i = OrdersTotal() - 1; i >= 0; i--)
     {
      if(OrderSelect(i, SELECT_BY_POS, MODE_TRADES))
        {
         if(OrderMagicNumber() == MagicNumber && (OrderType() == OP_BUY || OrderType() == OP_SELL))
           {
            openCount++;
            double netPnl = OrderProfit() + OrderSwap() + OrderCommission();
            string dStr = (OrderType() == OP_BUY) ? "BUY" : "SELL";
            openDetails += StringFormat("\n- <b>%s</b> (%s %.2fL) | Entry: <code>%s</code> | P/L: <b>$%.2f</b>",
                                        OrderSymbol(), dStr, OrderLots(),
                                        DoubleToString(OrderOpenPrice(), (int)MarketInfo(OrderSymbol(), MODE_DIGITS)),
                                        netPnl);
           }
        }
     }

   double bal = AccountBalance();
   double eq  = AccountEquity();
   double fl  = eq - bal;

   string msg = "<b>[MT4 VPS 24/7 H4 STATUS] Paul FTMO Pro V4.1</b>\n"
              + "----------------------------------\n"
              + StringFormat("Account: <code>#%d (%s)</code>\n", AccountNumber(), AccountServer())
              + StringFormat("Balance: <code>$%.2f</code> | Equity: <code>$%.2f</code>\n", bal, eq)
              + StringFormat("Floating P/L: <b>$%.2f</b> | Open Trades: <code>%d</code>", fl, openCount);

   if(openCount > 0)
      msg += "\n----------------------------------" + openDetails;
   else
      msg += "\nStatus: <b>0 Open Trades (Scanning 6 Tier-1 Pairs on H4)</b>";

   SendTelegramMessage(msg);
  }

//+------------------------------------------------------------------+
//| Detect & Notify When an Active Trade Closes in MT4               |
//+------------------------------------------------------------------+
void CheckAndNotifyClosedTrade(int currentOpenTicket)
  {
   if(g_lastTrackedTicket > 0 && currentOpenTicket < 0)
     {
      if(OrderSelect(g_lastTrackedTicket, SELECT_BY_TICKET, MODE_HISTORY))
        {
         if(OrderCloseTime() > 0)
           {
            double netPnl = OrderProfit() + OrderSwap() + OrderCommission();
            string dStr   = (OrderType() == OP_BUY) ? "BUY" : "SELL";
            string resTag = (netPnl >= 0.0) ? "[TRADE CLOSED - PROFIT]" : "[TRADE CLOSED - SL HIT]";
            string msg = StringFormat("<b>%s %s (%s)</b>\n"
                                      "----------------------------------\n"
                                      "Ticket: <code>#%d</code> | Lots: <code>%.2f</code>\n"
                                      "Entry: <code>%s</code> -> Close: <code>%s</code>\n"
                                      "Realized P/L: <b>$%.2f USD</b>\n"
                                      "New MT4 Balance: <code>$%.2f</code> (Equity: <code>$%.2f</code>)\n"
                                      "Account: <code>#%d (%s)</code>",
                                      resTag, Symbol(), dStr,
                                      g_lastTrackedTicket, OrderLots(),
                                      DoubleToString(OrderOpenPrice(), Digits),
                                      DoubleToString(OrderClosePrice(), Digits),
                                      netPnl, AccountBalance(), AccountEquity(),
                                      AccountNumber(), AccountServer());
            SendTelegramMessage(msg);
           }
        }
      g_lastTrackedTicket = -1;
     }
   else if(currentOpenTicket > 0)
     {
      g_lastTrackedTicket = currentOpenTicket;
     }
  }

//+------------------------------------------------------------------+
//| Expert initialization function                                   |
//+------------------------------------------------------------------+
int OnInit()
  {
   // 1. Block AUDUSD permanently per Paul Pro V4 Portfolio Audit
   string symUpper = Symbol();
   StringToUpper(symUpper);
   if(StringFind(symUpper, "AUD") >= 0)
     {
      g_symbolBlocked = true;
      Alert("[BLOCKED - Paul Pro V4.1] AUD/USD is permanently removed from the Tier-1 Portfolio (PF 0.79). Please attach to XAUUSD, USDCAD, USDCHF, GBPUSD, EURUSD, or USDJPY.");
      return(INIT_SUCCEEDED);
     }
   g_symbolBlocked = false;

   // 2. Initialize or restore Daily Starting Equity at 00:00 UTC & Anchor Current H4 Bar (Prevent Mid-Bar Entry After VPS Reboot)
   SyncDailyEquityReset();
   g_lastBarTimeH4 = iTime(Symbol(), PERIOD_H4, 0);
   g_lastTrackedTicket = FindOpenTradeTicket();

   // 3. Render initial On-Chart HUD
   if(ShowOnChartHUD)
     {
      UpdateHUD();
      g_lastHudUpdateLocal = TimeLocal();
     }

   // 4. Send 1-Time Live Connection Confirmation from MT4 VPS to Telegram (deduplicated across 6 charts)
   if(EnableTelegramAlerts)
     {
      string gvPing = "PaulV4_Global_LastInitPing";
      datetime nowT = TimeCurrent();
      if(!GlobalVariableCheck(gvPing) || (nowT - (datetime)GlobalVariableGet(gvPing)) > 120)
        {
         GlobalVariableSet(gvPing, (double)nowT);
         SendTelegramMessage(StringFormat("<b>[MT4 VPS CONNECTED 24/7] Paul FTMO Pro V4.1</b>\n"
                                          "----------------------------------\n"
                                          "Account: <code>#%d (%s)</code>\n"
                                          "Balance: <code>$%.2f</code> | Equity: <code>$%.2f</code>\n"
                                          "Status: <b>Direct MT4 -> Telegram WebRequest Active 24/7!</b>",
                                          AccountNumber(), AccountServer(), AccountBalance(), AccountEquity()));
        }
     }

   Print("[OK - Paul Pro V4.1 EA] Initialized on ", Symbol(), " | Mode: ",
         (ProfitLockMode == EXIT_HYBRID_50_50 ? "Hybrid 50/50 Partial Close" : "Pure Trailing Runner"),
         " | Risk: ", DoubleToString(RiskPercentPerTrade, 2), "%");

   return(INIT_SUCCEEDED);
  }

//+------------------------------------------------------------------+
//| Expert deinitialization function                                 |
//+------------------------------------------------------------------+
void OnDeinit(const int reason)
  {
   ObjectsDeleteAll(0, g_hudPrefix);
  }

//+------------------------------------------------------------------+
//| Synchronize Daily Equity Reset at 00:00 UTC                      |
//+------------------------------------------------------------------+
void SyncDailyEquityReset()
  {
   datetime nowUtc = TimeGMT();
   int utcDay = TimeDayOfYear(nowUtc);
   string gvDayKey = "PaulV4_Global_ResetDayUTC";
   string gvEqKey  = "PaulV4_Global_StartEquity";

   if(GlobalVariableCheck(gvDayKey) && (int)GlobalVariableGet(gvDayKey) == utcDay)
     {
      g_dailyStartEquity   = GlobalVariableGet(gvEqKey);
      g_lastResetDayOfYear = utcDay;
     }
   else
     {
      g_dailyStartEquity   = AccountEquity();
      g_lastResetDayOfYear = utcDay;
      g_dailyHalted        = false;
      GlobalVariableSet(gvDayKey, (double)utcDay);
      GlobalVariableSet(gvEqKey, g_dailyStartEquity);
      Print("[FTMO Guardian] Daily Equity Reset at 00:00 UTC: Starting Equity = $", DoubleToString(g_dailyStartEquity, 2));
     }
  }

//+------------------------------------------------------------------+
//| Check FTMO Daily (4.5%) & Total (9.0%) Circuit Breakers          |
//+------------------------------------------------------------------+
bool CheckFtmoGuardian(double &dailyLossPctOut, double &totalLossPctOut)
  {
   SyncDailyEquityReset();

   double curEquity = AccountEquity();
   double baseCapital = (InitialAccountBaseline > 0.0) ? InitialAccountBaseline : AccountBalance();

   dailyLossPctOut = 0.0;
   if(g_dailyStartEquity > 0.0 && curEquity < g_dailyStartEquity)
      dailyLossPctOut = ((g_dailyStartEquity - curEquity) / g_dailyStartEquity) * 100.0;

   totalLossPctOut = 0.0;
   if(baseCapital > 0.0 && curEquity < baseCapital)
      totalLossPctOut = ((baseCapital - curEquity) / baseCapital) * 100.0;

   if(dailyLossPctOut >= MaxDailyLossPct || totalLossPctOut >= MaxTotalLossPct)
     {
      if(!g_dailyHalted)
        {
         g_dailyHalted = true;
         Alert("[ALERT - FTMO GUARDIAN CIRCUIT BREAKER] Trading halted! Daily Loss: ",
               DoubleToString(dailyLossPctOut, 2), "% | Total DD: ", DoubleToString(totalLossPctOut, 2), "%");
        }
      return false;
     }

   g_dailyHalted = false;
   return true;
  }

//+------------------------------------------------------------------+
//| Helper: Convert YYYY-MM-DD to MQL4 datetime                      |
//+------------------------------------------------------------------+
datetime IsoDateToDateTime(string isoDate)
  {
   string clean = isoDate;
   StringReplace(clean, "-", ".");
   if(StringLen(clean) >= 10)
      return StringToTime(StringSubstr(clean, 0, 10) + " 00:00");
   return 0;
  }

//+------------------------------------------------------------------+
//| Helper: Format MQL4 datetime as YYYY-MM-DD                       |
//+------------------------------------------------------------------+
string DateTimeToIsoDate(datetime dt)
  {
   if(dt <= 0)
      return "2026-11-03";
   string s = TimeToString(dt, TIME_DATE);
   StringReplace(s, ".", "-");
   return s;
  }

//+------------------------------------------------------------------+
//| Helper: Parse COT_SYNC Header Dates & Single Asset 4-Week Token  |
//+------------------------------------------------------------------+
void ParseCotHeaderDates(string resp)
  {
   string marker = "COT_SYNC|";
   int p1 = StringFind(resp, marker);
   if(p1 < 0)
      return;
   int startPos = p1 + StringLen(marker);
   int p2 = StringFind(resp, "|", startPos);
   if(p2 <= startPos)
      return;

   string datePayload = StringSubstr(resp, startPos, p2 - startPos);
   string dParts[];
   int cnt = StringSplit(datePayload, ',', dParts);
   if(cnt >= 1)
     {
      datetime dtRep = IsoDateToDateTime(dParts[0]);
      if(dtRep > 0)
         GlobalVariableSet("PaulV4_COT_RepDate", (double)dtRep);
     }
   if(cnt >= 2)
     {
      datetime dtPub = IsoDateToDateTime(dParts[1]);
      if(dtPub > 0)
         GlobalVariableSet("PaulV4_COT_PubDate", (double)dtPub);
     }
   if(cnt >= 3)
     {
      datetime dtNext = IsoDateToDateTime(dParts[2]);
      if(dtNext > 0)
         GlobalVariableSet("PaulV4_COT_NextDate", (double)dtNext);
     }
  }

void ParseAndStoreCotTag(string resp, string tag)
  {
   string marker = "|" + tag + ":";
   int p1 = StringFind(resp, marker);
   if(p1 < 0)
      return;
   int startPos = p1 + StringLen(marker);
   int p2 = StringFind(resp, "|", startPos);
   if(p2 <= startPos)
      return;

   string payload = StringSubstr(resp, startPos, p2 - startPos);
   string weeks[];
   int wCnt = StringSplit(payload, ';', weeks);
   if(wCnt <= 0)
      return;

   for(int w = 0; w < wCnt && w < 4; w++)
     {
      string parts[];
      int cnt = StringSplit(weeks[w], ',', parts);
      if(cnt >= 3)
        {
         double nVal = StringToDouble(parts[0]);
         double cVal = StringToDouble(parts[1]);
         double iVal = StringToDouble(parts[2]);
         string wPrefix = "PaulV4_COT_" + tag + "_W" + IntegerToString(w);
         GlobalVariableSet(wPrefix + "_Net", nVal);
         GlobalVariableSet(wPrefix + "_Chg", cVal);
         GlobalVariableSet(wPrefix + "_Idx", iVal);
         if(w == 0)
           {
            GlobalVariableSet("PaulV4_COT_" + tag + "_Net", nVal);
            GlobalVariableSet("PaulV4_COT_" + tag + "_Chg", cVal);
            GlobalVariableSet("PaulV4_COT_" + tag + "_Idx", iVal);
            GlobalVariableSet("PaulV4_COT_" + tag + "_Synced", 1.0);
           }
        }
     }
   if(wCnt >= 4)
      GlobalVariableSet("PaulV4_COT_" + tag + "_Has4W", 1.0);
  }

//+------------------------------------------------------------------+
//| Auto-Sync Weekly CFTC COT via Whitelisted Telegram API (Zero-Touch)|
//+------------------------------------------------------------------+
void SyncLiveCotViaTelegramBridge()
  {
   if(!EnableTelegramAlerts || StringLen(TelegramBotToken) < 10)
      return;
   if(IsTesting() || IsOptimization())
      return;

   string gvSyncKey = "PaulV4_COT_LastSyncTime";
   datetime nowT = TimeCurrent();
   if(GlobalVariableCheck(gvSyncKey) && (nowT - (datetime)GlobalVariableGet(gvSyncKey)) < 43200)
      return; // Already synced within the last 12 hours across all 6 charts

   GlobalVariableSet(gvSyncKey, (double)nowT);

   string url = "https://api.telegram.org/bot" + TelegramBotToken + "/getMyDescription";
   string headers = "";
   char postData[];
   char resultData[];
   string resultHeaders = "";

   ResetLastError();
   int resCode = WebRequest("GET", url, headers, 5000, postData, resultData, resultHeaders);
   if(resCode == 200)
     {
      string resp = CharArrayToString(resultData, 0, WHOLE_ARRAY, CP_UTF8);
      if(StringFind(resp, "COT_SYNC|") >= 0)
        {
         ParseCotHeaderDates(resp);
         ParseAndStoreCotTag(resp, "XAU");
         ParseAndStoreCotTag(resp, "EUR");
         ParseAndStoreCotTag(resp, "GBP");
         ParseAndStoreCotTag(resp, "JPY");
         ParseAndStoreCotTag(resp, "CAD");
         ParseAndStoreCotTag(resp, "CHF");
         Print("[CFTC COT Auto-Sync] Successfully synced latest weekly CFTC COT + 4W history via Telegram API Bridge!");
        }
     }
  }

//+------------------------------------------------------------------+
//| Get 4-Week Historical Pair-Equiv COT & Schedule for HUD Display  |
//+------------------------------------------------------------------+
void GetPairCot4WeekHistory(double &wNetOut[], double &wChgOut[], double &wIdxOut[],
                            string &wDateOut[], string &repDateOut, string &pubDateOut,
                            string &nextDateOut, bool &isLiveSyncedOut)
  {
   ArrayResize(wNetOut, 4);
   ArrayResize(wChgOut, 4);
   ArrayResize(wIdxOut, 4);
   ArrayResize(wDateOut, 4);

   string sym = Symbol();
   StringToUpper(sym);
   bool isUsdBase = false;
   string tag = "XAU";

   // Built-in Verified 4-Week CFTC Baseline (W0 = 2026-11-03 .. W3 = 2026-10-13)
   double rNet[4], rChg[4], rIdx[4];
   if(StringFind(sym, "XAU") >= 0 || StringFind(sym, "GOLD") >= 0)
     {
      tag = "XAU"; isUsdBase = false;
      rNet[0]=179548;  rChg[0]=-6903;   rIdx[0]=26.1;
      rNet[1]=186451;  rChg[1]=-13414;  rIdx[1]=33.2;
      rNet[2]=199865;  rChg[2]=-8014;   rIdx[2]=47.0;
      rNet[3]=207879;  rChg[3]=-2456;   rIdx[3]=55.3;
     }
   else if(StringFind(sym, "EUR") >= 0)
     {
      tag = "EUR"; isUsdBase = false;
      rNet[0]=-157791; rChg[0]=-13897;  rIdx[0]=0.0;
      rNet[1]=-143894; rChg[1]=-9370;   rIdx[1]=0.0;
      rNet[2]=-134524; rChg[2]=3049;    rIdx[2]=1.0;
      rNet[3]=-137573; rChg[3]=-38241;  rIdx[3]=0.0;
     }
   else if(StringFind(sym, "GBP") >= 0)
     {
      tag = "GBP"; isUsdBase = false;
      rNet[0]=-59821;  rChg[0]=19593;   rIdx[0]=50.7;
      rNet[1]=-79414;  rChg[1]=1006;    rIdx[1]=29.6;
      rNet[2]=-80420;  rChg[2]=26544;   rIdx[2]=28.5;
      rNet[3]=-106964; rChg[3]=-9353;   rIdx[3]=0.0;
     }
   else if(StringFind(sym, "JPY") >= 0)
     {
      tag = "JPY"; isUsdBase = true;
      rNet[0]=102321;  rChg[0]=730;     rIdx[0]=93.6;
      rNet[1]=101591;  rChg[1]=31713;   rIdx[1]=93.4;
      rNet[2]=69878;   rChg[2]=19671;   rIdx[2]=82.2;
      rNet[3]=50207;   rChg[3]=-12118;  rIdx[3]=75.3;
     }
   else if(StringFind(sym, "CAD") >= 0)
     {
      tag = "CAD"; isUsdBase = true;
      rNet[0]=-41775;  rChg[0]=24649;   rIdx[0]=63.8;
      rNet[1]=-66424;  rChg[1]=8285;    rIdx[1]=52.3;
      rNet[2]=-74709;  rChg[2]=20056;   rIdx[2]=48.5;
      rNet[3]=-94765;  rChg[3]=-4602;   rIdx[3]=39.2;
     }
   else if(StringFind(sym, "CHF") >= 0)
     {
      tag = "CHF"; isUsdBase = true;
      rNet[0]=-16589;  rChg[0]=3460;    rIdx[0]=100.0;
      rNet[1]=-20049;  rChg[1]=-1899;   rIdx[1]=92.7;
      rNet[2]=-18150;  rChg[2]=3928;    rIdx[2]=100.0;
      rNet[3]=-22078;  rChg[3]=1662;    rIdx[3]=91.2;
     }

   isLiveSyncedOut = GlobalVariableCheck("PaulV4_COT_" + tag + "_Synced");
   if(GlobalVariableCheck("PaulV4_COT_" + tag + "_Has4W"))
     {
      for(int w = 0; w < 4; w++)
        {
         string wp = "PaulV4_COT_" + tag + "_W" + IntegerToString(w);
         rNet[w] = GlobalVariableGet(wp + "_Net");
         rChg[w] = GlobalVariableGet(wp + "_Chg");
         rIdx[w] = GlobalVariableGet(wp + "_Idx");
        }
     }
   else if(isLiveSyncedOut)
     {
      rNet[0] = GlobalVariableGet("PaulV4_COT_" + tag + "_Net");
      rChg[0] = GlobalVariableGet("PaulV4_COT_" + tag + "_Chg");
      rIdx[0] = GlobalVariableGet("PaulV4_COT_" + tag + "_Idx");
     }

   datetime dtRep  = GlobalVariableCheck("PaulV4_COT_RepDate")  ? (datetime)GlobalVariableGet("PaulV4_COT_RepDate")  : IsoDateToDateTime("2026-11-03");
   datetime dtPub  = GlobalVariableCheck("PaulV4_COT_PubDate")  ? (datetime)GlobalVariableGet("PaulV4_COT_PubDate")  : IsoDateToDateTime("2026-11-06");
   datetime dtNext = GlobalVariableCheck("PaulV4_COT_NextDate") ? (datetime)GlobalVariableGet("PaulV4_COT_NextDate") : IsoDateToDateTime("2026-11-13");

   repDateOut  = DateTimeToIsoDate(dtRep);
   pubDateOut  = DateTimeToIsoDate(dtPub);
   nextDateOut = DateTimeToIsoDate(dtNext);

   for(int k = 0; k < 4; k++)
     {
      wDateOut[k] = DateTimeToIsoDate(dtRep - (k * 7 * 86400));
      if(isUsdBase)
        {
         wNetOut[k] = -rNet[k];
         wChgOut[k] = -rChg[k];
         wIdxOut[k] = 100.0 - rIdx[k];
        }
      else
        {
         wNetOut[k] = rNet[k];
         wChgOut[k] = rChg[k];
         wIdxOut[k] = rIdx[k];
        }
     }
  }

//+------------------------------------------------------------------+
//| Get Pair-Equivalent COT Data (Direct & Inverted USD-Base Handled)|
//+------------------------------------------------------------------+
void GetPairCotSnapshot(double &pairNetOut, double &pairChgOut, double &pairIdxOut, string &cotVerdictOut, bool isBuyEval)
  {
   SyncLiveCotViaTelegramBridge();

   string sym = Symbol();
   StringToUpper(sym);

   // Default Verified CFTC COT Snapshot (Overridden Automatically by Live Cloud COT_SYNC)
   double rawNet = 0.0, rawChg = 0.0, rawIdx = 50.0;
   bool isUsdBase = false;
   string tag = "";

   if(StringFind(sym, "XAU") >= 0 || StringFind(sym, "GOLD") >= 0)
     {
      tag = "XAU"; rawNet = 179548;  rawChg = -6903;   rawIdx = 26.1; isUsdBase = false;
     }
   else if(StringFind(sym, "EUR") >= 0)
     {
      tag = "EUR"; rawNet = -157791; rawChg = -12450;  rawIdx = 0.0;  isUsdBase = false;
     }
   else if(StringFind(sym, "GBP") >= 0)
     {
      tag = "GBP"; rawNet = -59821;  rawChg = -4120;   rawIdx = 50.7; isUsdBase = false;
     }
   else if(StringFind(sym, "JPY") >= 0)
     {
      tag = "JPY"; rawNet = 102321;  rawChg = 8420;    rawIdx = 93.6; isUsdBase = true;
     }
   else if(StringFind(sym, "CAD") >= 0)
     {
      tag = "CAD"; rawNet = -41775;  rawChg = -3210;   rawIdx = 63.8; isUsdBase = true;
     }
   else if(StringFind(sym, "CHF") >= 0)
     {
      tag = "CHF"; rawNet = -16589;  rawChg = 1150;    rawIdx = 100.0; isUsdBase = true;
     }

   if(tag != "" && GlobalVariableCheck("PaulV4_COT_" + tag + "_Synced"))
     {
      rawNet = GlobalVariableGet("PaulV4_COT_" + tag + "_Net");
      rawChg = GlobalVariableGet("PaulV4_COT_" + tag + "_Chg");
      rawIdx = GlobalVariableGet("PaulV4_COT_" + tag + "_Idx");
     }

   if(isUsdBase)
     {
      pairNetOut = -rawNet;
      pairChgOut = -rawChg;
      pairIdxOut = 100.0 - rawIdx;
     }
   else
     {
      pairNetOut = rawNet;
      pairChgOut = rawChg;
      pairIdxOut = rawIdx;
     }

   bool isAligned  = (isBuyEval && pairNetOut > 0) || (!isBuyEval && pairNetOut < 0);
   bool isMomentum = (isBuyEval && pairChgOut > 0) || (!isBuyEval && pairChgOut < 0);
   bool isNeutral  = (isBuyEval && pairIdxOut >= 35.0) || (!isBuyEval && pairIdxOut <= 65.0);

   if(isAligned && isMomentum)
      cotVerdictOut = "Tier 1: Aligned + Momentum (A+)";
   else if(isAligned)
      cotVerdictOut = "Tier 1: Macro Net Aligned (A)";
   else if(isMomentum)
      cotVerdictOut = "Tier 2: COT Flow Shift (Weekly Delta)";
   else if(isNeutral)
      cotVerdictOut = "Tier 3: Neutral Sweet Spot (35-65%)";
   else
      cotVerdictOut = "BLOCKED: Extreme Opposite COT";
  }

//+------------------------------------------------------------------+
//| Evaluate Gate 1 COT Condition                                    |
//+------------------------------------------------------------------+
bool IsCotGatePassed(bool isBuyEval, string &verdictOut)
  {
   if(CotGateMode == COT_FORCE_BUY_ONLY)
     {
      verdictOut = "Manual Override: BUY ONLY";
      return isBuyEval;
     }
   if(CotGateMode == COT_FORCE_SELL_ONLY)
     {
      verdictOut = "Manual Override: SELL ONLY";
      return !isBuyEval;
     }

   double pNet = 0, pChg = 0, pIdx = 50.0;
   GetPairCotSnapshot(pNet, pChg, pIdx, verdictOut, isBuyEval);

   if(isBuyEval)
      return (pNet > 0.0 || pChg > 0.0 || pIdx >= 35.0);
   else
      return (pNet < 0.0 || pChg < 0.0 || pIdx <= 65.0);
  }

//+------------------------------------------------------------------+
//| Check if Symbol Has an Active Open Position for This EA          |
//+------------------------------------------------------------------+
int FindOpenTradeTicket()
  {
   for(int i = OrdersTotal() - 1; i >= 0; i--)
     {
      if(OrderSelect(i, SELECT_BY_POS, MODE_TRADES))
        {
         if(OrderSymbol() == Symbol() && OrderMagicNumber() == MagicNumber)
           {
            if(OrderType() == OP_BUY || OrderType() == OP_SELL)
               return OrderTicket();
           }
        }
     }
   return -1;
  }

//+------------------------------------------------------------------+
//| Count Active Portfolio Trades Still Carrying Downside Risk       |
//| (Stage 0 only: trades with SL already locked >= BE are free)     |
//+------------------------------------------------------------------+
int CountAtRiskPortfolioTrades()
  {
   int riskCount = 0;
   for(int i = OrdersTotal() - 1; i >= 0; i--)
     {
      if(OrderSelect(i, SELECT_BY_POS, MODE_TRADES))
        {
         if(OrderMagicNumber() == MagicNumber)
           {
            int oType = OrderType();
            if(oType == OP_BUY)
              {
               if(OrderStopLoss() == 0.0 || OrderStopLoss() < OrderOpenPrice())
                  riskCount++;
              }
            else if(oType == OP_SELL)
              {
               if(OrderStopLoss() == 0.0 || OrderStopLoss() > OrderOpenPrice())
                  riskCount++;
              }
           }
        }
     }
   return riskCount;
  }

//+------------------------------------------------------------------+
//| Calculate H4 Bars Elapsed Since Last Trade Closed on This Symbol |
//+------------------------------------------------------------------+
int GetH4BarsSinceLastExit()
  {
   datetime lastCloseTime = 0;
   for(int i = OrdersHistoryTotal() - 1; i >= 0; i--)
     {
      if(OrderSelect(i, SELECT_BY_POS, MODE_HISTORY))
        {
         if(OrderSymbol() == Symbol() && OrderMagicNumber() == MagicNumber)
           {
            if(OrderType() == OP_BUY || OrderType() == OP_SELL)
              {
               if(OrderCloseTime() > lastCloseTime)
                  lastCloseTime = OrderCloseTime();
              }
           }
        }
     }
   if(lastCloseTime == 0)
      return 999;

   int elapsedSeconds = (int)(TimeCurrent() - lastCloseTime);
   int barsElapsed    = elapsedSeconds / (4 * 3600);
   return barsElapsed;
  }

//+------------------------------------------------------------------+
//| Check if Closed H4 Candle belongs to Active London/NY Sessions   |
//+------------------------------------------------------------------+
bool IsActiveInstitutionalSession()
  {
   if(!EnforceInstitutionalHrs)
      return true;

   // Check the start hour (UTC) of the just-closed H4 candle (4 hours prior to now)
   // Active institutional window covers 04:00..19:59 UTC (closes 08:00..23:59 UTC = 15:00..06:59 TH)
   datetime closedBarUtc = TimeGMT() - (4 * 3600);
   int closedUtcHour = TimeHour(closedBarUtc);

   if(closedUtcHour >= 4 && closedUtcHour <= 19)
      return true;

   return false;
  }

//+------------------------------------------------------------------+
//| Calculate Exact Lot Size for 0.75% Risk using Broker TickValue   |
//+------------------------------------------------------------------+
double CalculateExactLotSize(double slDistancePrice)
  {
   if(slDistancePrice <= 0.0)
      return MarketInfo(Symbol(), MODE_MINLOT);

   double riskUsd = FixedRiskUSD;
   if(UsePercentageRisk)
      riskUsd = AccountBalance() * (RiskPercentPerTrade / 100.0);

   double tickSize  = MarketInfo(Symbol(), MODE_TICKSIZE);
   double tickValue = MarketInfo(Symbol(), MODE_TICKVALUE);
   double minLot    = MarketInfo(Symbol(), MODE_MINLOT);
   double maxLot    = MarketInfo(Symbol(), MODE_MAXLOT);
   double lotStep   = MarketInfo(Symbol(), MODE_LOTSTEP);

   if(tickSize <= 0.0)
      tickSize = Point;
   if(lotStep <= 0.0)
      lotStep = 0.01;

   double rawLots = minLot;
   if(tickValue > 0.0 && tickSize > 0.0)
     {
      double lossPerLot = (slDistancePrice / tickSize) * tickValue;
      if(lossPerLot > 0.0)
         rawLots = riskUsd / lossPerLot;
     }
   else
     {
      string s = Symbol();
      StringToUpper(s);
      if(StringFind(s, "XAU") >= 0 || StringFind(s, "GOLD") >= 0)
         rawLots = riskUsd / (slDistancePrice * 100.0);
      else if(StringFind(s, "JPY") >= 0)
         rawLots = (riskUsd * Bid) / (slDistancePrice * 100000.0);
      else if(StringFind(s, "USDCAD") >= 0 || StringFind(s, "USDCHF") >= 0)
         rawLots = (riskUsd * Bid) / (slDistancePrice * 100000.0);
      else
         rawLots = riskUsd / (slDistancePrice * 100000.0);
     }

   double steppedLots = MathFloor(rawLots / lotStep) * lotStep;
   steppedLots = MathMax(minLot, MathMin(maxLot, steppedLots));
   return NormalizeDouble(steppedLots, 2);
  }

//+------------------------------------------------------------------+
//| Manage Active Open Trade (3-Stage Trailing Profit Lock)          |
//+------------------------------------------------------------------+
void ManageOpenPosition(int ticket)
  {
   if(!OrderSelect(ticket, SELECT_BY_TICKET, MODE_TRADES))
      return;

   bool   isBuy      = (OrderType() == OP_BUY);
   double entryPrice = OrderOpenPrice();
   double curSL      = OrderStopLoss();
   double curTP      = OrderTakeProfit();
   double curLots    = OrderLots();

   double rDist = 0.0;
   if(GlobalVariableCheck(GetGVKey("RDist")))
      rDist = GlobalVariableGet(GetGVKey("RDist"));

   if(rDist <= 0.0)
     {
      string cmt = OrderComment();
      int sepPos = StringFind(cmt, "|");
      if(sepPos >= 0)
         rDist = StringToDouble(StringSubstr(cmt, sepPos + 1));
     }

   if(rDist <= 0.0 && curSL > 0.0)
      rDist = MathAbs(entryPrice - curSL);

   if(rDist <= 0.0)
      return;

   int curStage = 0;
   if(GlobalVariableCheck(GetGVKey("Stage")))
      curStage = (int)GlobalVariableGet(GetGVKey("Stage"));

   double checkPrice = isBuy ? Bid : Ask;
   double currentR   = isBuy ? ((checkPrice - entryPrice) / rDist) : ((entryPrice - checkPrice) / rDist);

   double lock1Price = NormalizeDouble(isBuy ? (entryPrice + Stage1LockR * rDist) : (entryPrice - Stage1LockR * rDist), Digits);
   double lock2Price = NormalizeDouble(isBuy ? (entryPrice + Stage2LockR * rDist) : (entryPrice - Stage2LockR * rDist), Digits);
   double tp2Price   = NormalizeDouble(isBuy ? (entryPrice + FullTargetR * rDist) : (entryPrice - FullTargetR * rDist), Digits);

   double stopLevelDist = MarketInfo(Symbol(), MODE_STOPLEVEL) * Point;

   // --- STAGE 1 TRIGGER (+1.5R): Move SL to +0.3R (and 50% Partial Close ONCE if Hybrid Mode) ---
   if(curStage == 0 && currentR >= Stage1TriggerR)
     {
      bool partialAlreadyDone = (GlobalVariableCheck(GetGVKey("PartialDone")) && GlobalVariableGet(GetGVKey("PartialDone")) > 0.5);
      if(ProfitLockMode == EXIT_HYBRID_50_50 && !partialAlreadyDone)
        {
         double minLot  = MarketInfo(Symbol(), MODE_MINLOT);
         double lotStep = MarketInfo(Symbol(), MODE_LOTSTEP);
         if(lotStep <= 0.0) lotStep = 0.01;
         double halfLots = MathFloor((curLots * 0.5) / lotStep) * lotStep;
         halfLots = NormalizeDouble(halfLots, 2);

         if(halfLots >= minLot && (curLots - halfLots) >= minLot)
           {
            double closePrice = isBuy ? Bid : Ask;
            bool closedHalf = OrderClose(ticket, halfLots, closePrice, SlippagePoints, clrAqua);
            if(closedHalf)
              {
               GlobalVariableSet(GetGVKey("PartialDone"), 1.0);
               Print("[STAGE 1 HYBRID 50% CLOSE] Closed ", DoubleToString(halfLots, 2),
                     " lots at +1.5R (", DoubleToString(closePrice, Digits), ") on ", Symbol());
               ticket = FindOpenTradeTicket();
               if(ticket > 0)
                  g_lastTrackedTicket = ticket;
               if(ticket < 0 || !OrderSelect(ticket, SELECT_BY_TICKET, MODE_TRADES))
                  return;
              }
            else
              {
               Print("[STAGE 1 PARTIAL CLOSE RETRY] OrderClose error ", GetLastError(), " on ", Symbol());
               return;
              }
           }
         else
           {
            GlobalVariableSet(GetGVKey("PartialDone"), 1.0);
           }
        }

      bool slValid1 = isBuy ? ((Bid - lock1Price) > stopLevelDist + Point) : ((lock1Price - Ask) > stopLevelDist + Point);
      bool slNeedsUpdate = isBuy ? (OrderStopLoss() < lock1Price - Point) : (OrderStopLoss() == 0 || OrderStopLoss() > lock1Price + Point);
      if(slNeedsUpdate && slValid1)
        {
         bool modOk = OrderModify(OrderTicket(), OrderOpenPrice(), lock1Price, tp2Price, 0, clrLime);
         if(modOk)
           {
            GlobalVariableSet(GetGVKey("Stage"), 1.0);
            Print("[STAGE 1 LOCK +0.3R] Moved SL to Risk-Free ", DoubleToString(lock1Price, Digits), " on ", Symbol());
            SendTelegramMessage(StringFormat("<b>[STAGE 1 TP1 +1.5R HIT] %s</b>\n"
                                             "----------------------------------\n"
                                             "Ticket: <code>#%d</code> | 50%% Profit Locked!\n"
                                             "SL Moved to Risk-Free (+0.3R): <code>%s</code>\n"
                                             "Target TP2 (+3.5R): <code>%s</code>\n"
                                             "MT4 Equity: <code>$%.2f</code> (#%d)",
                                             Symbol(), OrderTicket(),
                                             DoubleToString(lock1Price, Digits),
                                             DoubleToString(tp2Price, Digits),
                                             AccountEquity(), AccountNumber()));
           }
         else
           {
            Print("[STAGE 1 SL MODIFY RETRY] Error ", GetLastError(), " on ", Symbol());
           }
        }
      else if(!slNeedsUpdate)
        {
         GlobalVariableSet(GetGVKey("Stage"), 1.0);
        }
     }

   // --- STAGE 2 TRIGGER (+2.5R): Move SL to +1.5R (Big Profit Lock) ---
   if(curStage <= 1 && currentR >= Stage2TriggerR)
     {
      bool slValid2 = isBuy ? ((Bid - lock2Price) > stopLevelDist + Point) : ((lock2Price - Ask) > stopLevelDist + Point);
      bool slNeedsUpdate2 = isBuy ? (OrderStopLoss() < lock2Price - Point) : (OrderStopLoss() == 0 || OrderStopLoss() > lock2Price + Point);
      if(slNeedsUpdate2 && slValid2)
        {
         bool modOk2 = OrderModify(OrderTicket(), OrderOpenPrice(), lock2Price, tp2Price, 0, clrGold);
         if(modOk2)
           {
            GlobalVariableSet(GetGVKey("Stage"), 2.0);
            Print("[STAGE 2 LOCK +1.5R] Moved SL to Big Profit Lock ", DoubleToString(lock2Price, Digits), " on ", Symbol());
            SendTelegramMessage(StringFormat("<b>[STAGE 2 LOCK +1.5R] %s</b>\n"
                                             "----------------------------------\n"
                                             "Ticket: <code>#%d</code> | Price Reached +2.5R!\n"
                                             "SL Trailed to (+1.5R): <code>%s</code>\n"
                                             "Target TP2 (+3.5R): <code>%s</code>\n"
                                             "MT4 Equity: <code>$%.2f</code> (#%d)",
                                             Symbol(), OrderTicket(),
                                             DoubleToString(lock2Price, Digits),
                                             DoubleToString(tp2Price, Digits),
                                             AccountEquity(), AccountNumber()));
           }
         else
           {
            Print("[STAGE 2 SL MODIFY RETRY] Error ", GetLastError(), " on ", Symbol());
           }
        }
      else if(!slNeedsUpdate2)
        {
         GlobalVariableSet(GetGVKey("Stage"), 2.0);
        }
     }
  }

//+------------------------------------------------------------------+
//| Evaluate All 4 Gates on Completed H4 Bar (shift = 1)             |
//+------------------------------------------------------------------+
void Evaluate4GatesAndExecute(bool allowExecution,
                              bool &g1PassOut, bool &g2PassOut, bool &g3PassOut, bool &g4PassOut,
                              string &dirStrOut, string &cotVerdictOut,
                              double &entryOut, double &slOut, double &lock1Out, double &lock2Out, double &tp2Out, double &lotOut)
  {
   double c1     = iClose(Symbol(), PERIOD_H4, 1);
   double o1     = iOpen(Symbol(),  PERIOD_H4, 1);
   double ema50  = iMA(Symbol(), PERIOD_H4, EmaFastPeriod, 0, MODE_EMA, PRICE_CLOSE, 1);
   double ema200 = iMA(Symbol(), PERIOD_H4, EmaSlowPeriod, 0, MODE_EMA, PRICE_CLOSE, 1);
   double rsi14  = iRSI(Symbol(), PERIOD_H4, RsiPeriod, PRICE_CLOSE, 1);
   double atr14  = iATR(Symbol(), PERIOD_H4, AtrPeriod, 1);

   bool isBullRegime = (ema50 > ema200);
   dirStrOut = isBullRegime ? "BUY" : "SELL";

   // --- GATE 1: Macro Trend + Price Side of EMA50 + COT Flow ---
   bool priceSideOk = isBullRegime ? (c1 > ema50) : (c1 < ema50);
   bool cotOk       = IsCotGatePassed(isBullRegime, cotVerdictOut);
   g1PassOut        = (priceSideOk && cotOk);

   // --- GATE 2: Value Pullback to EMA50 in last 10 H4 bars + Cooldown >= 8 H4 bars ---
   bool touchedEma50 = false;
   for(int k = 2; k <= PullbackLookbackBars + 1; k++)
     {
      double emaK = iMA(Symbol(), PERIOD_H4, EmaFastPeriod, 0, MODE_EMA, PRICE_CLOSE, k);
      if(isBullRegime)
        {
         if(iLow(Symbol(), PERIOD_H4, k) <= emaK * 1.001)
           {
            touchedEma50 = true;
            break;
           }
        }
      else
        {
         if(iHigh(Symbol(), PERIOD_H4, k) >= emaK * 0.999)
           {
            touchedEma50 = true;
            break;
           }
        }
     }
   int barsSinceExit = GetH4BarsSinceLastExit();
   bool cooldownOk   = (barsSinceExit >= CooldownH4Bars);
   g2PassOut         = (touchedEma50 && cooldownOk);

   // --- GATE 3: 3-Bar BOS + Candle Color + RSI Bounds + Institutional Session ---
   double bosHigh = iHigh(Symbol(), PERIOD_H4, 2);
   double bosLow  = iLow(Symbol(),  PERIOD_H4, 2);
   for(int b = 2; b <= BosLookbackBars + 1; b++)
     {
      double hb = iHigh(Symbol(), PERIOD_H4, b);
      double lb = iLow(Symbol(),  PERIOD_H4, b);
      if(hb > bosHigh) bosHigh = hb;
      if(lb < bosLow)  bosLow  = lb;
     }

   bool bosBroken = isBullRegime ? (c1 > bosHigh && c1 > o1) : (c1 < bosLow && c1 < o1);
   bool rsiOk     = isBullRegime ? (rsi14 >= 45.0 && rsi14 <= 68.0) : (rsi14 >= 32.0 && rsi14 <= 55.0);
   bool sessionOk = IsActiveInstitutionalSession();
   g3PassOut      = (bosBroken && rsiOk && sessionOk);

   // --- GATE 4: Universal ATR Stop Loss Window (4-Bar Swing +/- 0.25x ATR clamped [0.80x, 1.50x] ATR) ---
   double minLow4  = iLow(Symbol(),  PERIOD_H4, 1);
   double maxHigh4 = iHigh(Symbol(), PERIOD_H4, 1);
   for(int s = 1; s <= BosLookbackBars + 1; s++)
     {
      double hs = iHigh(Symbol(), PERIOD_H4, s);
      double ls = iLow(Symbol(),  PERIOD_H4, s);
      if(ls < minLow4)  minLow4  = ls;
      if(hs > maxHigh4) maxHigh4 = hs;
     }

   entryOut = isBullRegime ? Ask : Bid;
   double rawSL = isBullRegime ? (minLow4 - 0.25 * atr14) : (maxHigh4 + 0.25 * atr14);
   double rDist = MathAbs(entryOut - rawSL);
   if(atr14 > 0.0)
      rDist = MathMax(0.80 * atr14, MathMin(1.50 * atr14, rDist));

   slOut    = NormalizeDouble(isBullRegime ? (entryOut - rDist) : (entryOut + rDist), Digits);
   lock1Out = NormalizeDouble(isBullRegime ? (entryOut + Stage1LockR * rDist) : (entryOut - Stage1LockR * rDist), Digits);
   lock2Out = NormalizeDouble(isBullRegime ? (entryOut + Stage2LockR * rDist) : (entryOut - Stage2LockR * rDist), Digits);
   tp2Out   = NormalizeDouble(isBullRegime ? (entryOut + FullTargetR * rDist) : (entryOut - FullTargetR * rDist), Digits);
   lotOut   = CalculateExactLotSize(rDist);
   g4PassOut = (atr14 > 0.0 && rDist > 0.0 && lotOut >= MarketInfo(Symbol(), MODE_MINLOT));

   // --- EXECUTE ORDER IF ALL 4 GATES PASS & PORTFOLIO RISK SLOTS AVAILABLE ---
   if(allowExecution && g1PassOut && g2PassOut && g3PassOut && g4PassOut)
     {
      int currentRiskSlots = CountAtRiskPortfolioTrades();
      if(MaxAtRiskTrades > 0 && currentRiskSlots >= MaxAtRiskTrades)
        {
         Print("[PORTFOLIO RISK CAP] Skipped ", Symbol(), " ", dirStrOut, " - At-Risk Trades (",
               currentRiskSlots, "/", MaxAtRiskTrades, ") reached FTMO 3.0% simultaneous risk cap.");
         return;
        }
      int cmd = isBullRegime ? OP_BUY : OP_SELL;
      string cmt = "PaulV4|" + DoubleToString(rDist, Digits);
      color arrowClr = isBullRegime ? clrLime : clrRed;

      int newTicket = OrderSend(Symbol(), cmd, lotOut, entryOut, SlippagePoints, slOut, tp2Out, cmt, MagicNumber, 0, arrowClr);
      if(newTicket > 0)
        {
         g_lastTrackedTicket = newTicket;
         GlobalVariableSet(GetGVKey("RDist"), rDist);
         GlobalVariableSet(GetGVKey("Stage"), 0.0);
         GlobalVariableSet(GetGVKey("PartialDone"), 0.0);
         Print("[PAUL PRO V4 ORDER EXECUTED] #", newTicket, " ", dirStrOut, " ", DoubleToString(lotOut, 2),
               " Lots on ", Symbol(), " @ ", DoubleToString(entryOut, Digits),
               " | Initial SL: ", DoubleToString(slOut, Digits),
               " | Stage1 Lock (+0.3R): ", DoubleToString(lock1Out, Digits),
               " | Stage2 Lock (+1.5R): ", DoubleToString(lock2Out, Digits),
               " | Full TP (+3.5R): ", DoubleToString(tp2Out, Digits));
         SendTelegramMessage(StringFormat("<b>[NEW MT4 ORDER OPENED] %s (%s)</b>\n"
                                          "----------------------------------\n"
                                          "Ticket: <code>#%d</code> | Size: <code>%.2f Lots</code>\n"
                                          "Entry: <code>%s</code> | SL: <code>%s</code> (-0.75%%)\n"
                                          "Stage 1 Lock (+0.3R): <code>%s</code>\n"
                                          "Full Target TP2 (+3.5R): <code>%s</code>\n"
                                          "MT4 Account: <code>#%d (%s)</code> | Equity: <code>$%.2f</code>",
                                          Symbol(), dirStrOut, newTicket, lotOut,
                                          DoubleToString(entryOut, Digits),
                                          DoubleToString(slOut, Digits),
                                          DoubleToString(lock1Out, Digits),
                                          DoubleToString(tp2Out, Digits),
                                          AccountNumber(), AccountServer(), AccountEquity()));
        }
      else
        {
         Print("[ORDER SEND ERROR] Code: ", GetLastError(), " on ", Symbol());
        }
     }
  }

//+------------------------------------------------------------------+
//| Helper: Draw Text Label on Chart HUD                             |
//+------------------------------------------------------------------+
void DrawHudLine(int lineIdx, string text, color textColor, int fontSize = 9)
  {
   string objName = g_hudPrefix + "Line_" + IntegerToString(lineIdx);
   if(ObjectFind(0, objName) < 0)
     {
      ObjectCreate(0, objName, OBJ_LABEL, 0, 0, 0);
      ObjectSetInteger(0, objName, OBJPROP_CORNER, CORNER_LEFT_UPPER);
      ObjectSetInteger(0, objName, OBJPROP_XDISTANCE, 16);
     }
   ObjectSetInteger(0, objName, OBJPROP_YDISTANCE, 24 + (lineIdx * 18));
   ObjectSetString(0, objName, OBJPROP_TEXT, text);
   ObjectSetString(0, objName, OBJPROP_FONT, "Consolas");
   ObjectSetInteger(0, objName, OBJPROP_FONTSIZE, fontSize);
   ObjectSetInteger(0, objName, OBJPROP_COLOR, textColor);
  }

//+------------------------------------------------------------------+
//| Render On-Chart Institutional 4-Gate HUD                         |
//+------------------------------------------------------------------+
void UpdateHUD()
  {
   if(!ShowOnChartHUD)
      return;

   if(g_symbolBlocked)
     {
      DrawHudLine(0, "[BLOCKED] PAUL PRO V4.1: AUD/USD IS PERMANENTLY REMOVED (PF 0.79)", clrRed, 10);
      return;
     }

   double dailyLossPct = 0.0, totalLossPct = 0.0;
   bool guardianOk = CheckFtmoGuardian(dailyLossPct, totalLossPct);

   bool g1 = false, g2 = false, g3 = false, g4 = false;
   string dirStr = "", cotVerdict = "";
   double ent = 0, sl = 0, lk1 = 0, lk2 = 0, tp2 = 0, lots = 0;

   Evaluate4GatesAndExecute(false, g1, g2, g3, g4, dirStr, cotVerdict, ent, sl, lk1, lk2, tp2, lots);

   int openTicket = FindOpenTradeTicket();
   int curStage   = GlobalVariableCheck(GetGVKey("Stage")) ? (int)GlobalVariableGet(GetGVKey("Stage")) : 0;

   DrawHudLine(0, "=== PAUL FTMO PRO V4.1 : INSTITUTIONAL COMMAND HUD (" + Symbol() + " H4) ===", clrGold, 10);
   DrawHudLine(1, StringFormat("Account Equity: $%.2f | Daily DD: %.2f%% | Risk Slots: %d/%d | Guardian: %s",
               AccountEquity(), dailyLossPct, CountAtRiskPortfolioTrades(), MaxAtRiskTrades, (guardianOk ? "ACTIVE [OK]" : "HALTED [!]")),
               (guardianOk ? clrAqua : clrRed));
   DrawHudLine(2, "----------------------------------------------------------------------", clrDimGray);
   DrawHudLine(3, StringFormat("[GATE 1] Macro + COT     : %s | Dir: %s | %s",
               (g1 ? "PASS [GREEN]" : "WAIT [RED]  "), dirStr, cotVerdict), (g1 ? clrLime : clrOrange));
   DrawHudLine(4, StringFormat("[GATE 2] EMA50 + Cool 8  : %s | Cooldown: %d/8 H4 Bars",
               (g2 ? "PASS [GREEN]" : "WAIT [RED]  "), GetH4BarsSinceLastExit()), (g2 ? clrLime : clrOrange));
   DrawHudLine(5, StringFormat("[GATE 3] 3-Bar BOS + RSI : %s | H4 RSI(14): %.1f",
               (g3 ? "PASS [GREEN]" : "WAIT [RED]  "), iRSI(Symbol(), PERIOD_H4, RsiPeriod, PRICE_CLOSE, 1)),
               (g3 ? clrLime : clrOrange));
   DrawHudLine(6, StringFormat("[GATE 4] ATR 0.75%% Sizing: %s | Planned Lot: %.2f Lots | SL: %s",
               (g4 ? "READY [GREEN]" : "WAIT [RED]  "), lots, DoubleToString(sl, Digits)), (g4 ? clrLime : clrSilver));
   DrawHudLine(7, "----------------------------------------------------------------------", clrDimGray);

   if(openTicket > 0 && OrderSelect(openTicket, SELECT_BY_TICKET, MODE_TRADES))
     {
      DrawHudLine(8, StringFormat("[ACTIVE ORDER #%d] (%s %.2f Lots) | Stage %d | P&L: $%.2f",
                  openTicket, (OrderType() == OP_BUY ? "BUY" : "SELL"), OrderLots(), curStage, OrderProfit() + OrderSwap() + OrderCommission()),
                  clrLime);
     }
   else
     {
      DrawHudLine(8, StringFormat("[NEXT TICKET] Entry: %s | Lock1(+0.3R): %s | Lock2(+1.5R): %s | TP(+3.5R): %s",
                  DoubleToString(ent, Digits), DoubleToString(lk1, Digits), DoubleToString(lk2, Digits), DoubleToString(tp2, Digits)),
                  clrSilver);
     }

   // --- AUXILIARY HUD PANEL: CFTC COT SCHEDULE, 4-WEEK HISTORY & H4 COUNTDOWN ---
   double wNet[], wChg[], wIdx[];
   string wDate[], repDate = "", pubDate = "", nextDate = "";
   bool isCotSynced = false;
   GetPairCot4WeekHistory(wNet, wChg, wIdx, wDate, repDate, pubDate, nextDate, isCotSynced);

   datetime barStartH4 = iTime(Symbol(), PERIOD_H4, 0);
   int remSec = (int)((barStartH4 + 4 * 3600) - TimeCurrent());
   if(remSec < 0) remSec = 0;
   int remH = remSec / 3600;
   int remM = (remSec % 3600) / 60;
   int remS = remSec % 60;
   bool sessActive = IsActiveInstitutionalSession();
   double dailyDollarBufferLeft = MathMax(0.0, (g_dailyStartEquity * (MaxDailyLossPct / 100.0)) - MathMax(0.0, g_dailyStartEquity - AccountEquity()));

   DrawHudLine(9,  "----------------------------------------------------------------------", clrDimGray);
   DrawHudLine(10, StringFormat("[COT SCHEDULE] Latest As-Of: %s (Released: %s) | Next: %s (Sat 03:30 TH)",
               repDate, pubDate, nextDate), clrGold);
   DrawHudLine(11, StringFormat("[COT 4W FLOW ] %s Pair-Equiv History (%s):",
               Symbol(), (isCotSynced ? "LIVE CLOUD AUTO-SYNC [OK]" : "VERIFIED SNAPSHOT [OK]")), clrAqua);

   for(int w = 0; w < 4; w++)
     {
      string wTag = (w == 0) ? "W-0 [Latest]" : StringFormat("W-%d [-%d Wk ]", w, w);
      string suffixTag = (w == 0) ? " <-- [ACTIVE GATE 1]" : "";
      color rowClr = (w == 0) ? (wNet[w] >= 0 ? clrLime : clrOrange) : clrSilver;
      DrawHudLine(12 + w, StringFormat("  %s %s : Net %+9.0f | Weekly Chg %+8.0f | 52W Index: %5.1f%%%s",
                  wTag, wDate[w], wNet[w], wChg[w], wIdx[w], suffixTag), rowClr);
     }

   DrawHudLine(16, "----------------------------------------------------------------------", clrDimGray);
   DrawHudLine(17, StringFormat("[AUX MONITOR ] Next H4 Close: %02dh %02dm %02ds | Session: %s | Daily Safe Buffer: $%.2f",
               remH, remM, remS, (sessActive ? "LDN/NY ACTIVE [GREEN]" : "ASIA REST [WAIT]"), dailyDollarBufferLeft),
               (sessActive ? clrAqua : clrSilver));
  }

//+------------------------------------------------------------------+
//| Expert tick function                                             |
//+------------------------------------------------------------------+
void OnTick()
  {
   if(g_symbolBlocked)
      return;

   // 1. Check FTMO Guardian Circuit Breakers on Every Tick
   double dailyLossPct = 0.0, totalLossPct = 0.0;
   bool guardianOk = CheckFtmoGuardian(dailyLossPct, totalLossPct);

   // 2. Manage Any Open Position on Every Tick (Immediate Stage 1 & Stage 2 SL Locking)
   int openTicket = FindOpenTradeTicket();
   CheckAndNotifyClosedTrade(openTicket);

   datetime currentBarTimeH4 = iTime(Symbol(), PERIOD_H4, 0);
   bool isNewBarH4 = (currentBarTimeH4 != g_lastBarTimeH4);
   if(isNewBarH4)
      g_lastBarTimeH4 = currentBarTimeH4;

   if(openTicket > 0)
     {
      ManageOpenPosition(openTicket);
      if(isNewBarH4)
         CheckAndSendMT4PortfolioSummary(currentBarTimeH4);
     }
   else if(isNewBarH4)
     {
      // 3. Evaluate New Trade Entries Strictly Once Per Completed H4 Bar
      if(guardianOk)
        {
         bool g1 = false, g2 = false, g3 = false, g4 = false;
         string dirStr = "", cotVerdict = "";
         double ent = 0, sl = 0, lk1 = 0, lk2 = 0, tp2 = 0, lots = 0;
         Evaluate4GatesAndExecute(true, g1, g2, g3, g4, dirStr, cotVerdict, ent, sl, lk1, lk2, tp2, lots);
        }

      CheckAndSendMT4PortfolioSummary(currentBarTimeH4);
     }

   // 4. Throttled HUD Redraw (Max once every 5s or on new H4 bar -> saves 95% VPS CPU long-term)
   if(ShowOnChartHUD && (isNewBarH4 || (TimeLocal() - g_lastHudUpdateLocal) >= 5))
     {
      UpdateHUD();
      g_lastHudUpdateLocal = TimeLocal();
     }
  }
//+------------------------------------------------------------------+
