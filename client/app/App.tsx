import { Route, Routes } from 'react-router-dom';
import { Header } from '../widgets/Header';
import { PwaUpdatePrompt } from '../widgets/PwaUpdatePrompt';
import { PullToRefresh } from '../widgets/PullToRefresh';
import { AppProvider, useAppContext } from './providers/AppContext';
import { ThemeProvider } from './providers/ThemeContext';
import { ToastProvider } from './providers/ToastContext';
import { StockPage } from '../pages/trading/StockPage';
import './App.css';

function AppShell() {
  const { bootstrapError } = useAppContext();

  return (
    <div className="app">
      <PwaUpdatePrompt />
      {/* 최상단에서 아래로 당기면 전체 새로고침(터치/PWA 전용) */}
      <PullToRefresh />
      <Header />

      {bootstrapError && <div className="banner error">{bootstrapError}</div>}

      <Routes>
        <Route path="/" element={<StockPage />} />
        <Route path="/portfolio" element={<StockPage />} />
        <Route path="/stock/:symbol" element={<StockPage />} />
        {/* 알 수 없는 경로(제거된 /backtest·/server-ai 북마크 등)는 투자 화면으로 */}
        <Route path="*" element={<StockPage />} />
      </Routes>
    </div>
  );
}

function App() {
  return (
    <ThemeProvider>
      <ToastProvider>
        <AppProvider>
          <AppShell />
        </AppProvider>
      </ToastProvider>
    </ThemeProvider>
  );
}

export default App;
