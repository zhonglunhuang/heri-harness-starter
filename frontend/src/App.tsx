// 畫面的路由：一個網址一個頁面（frontend/src/pages/），外框是 AppShell。
import { BrowserRouter, Route, Routes } from 'react-router-dom';
import { AuthProvider } from './auth';
import { AppShell } from './components/AppShell';
import { RequireLogin } from './components/RequireLogin';
import { RequireRole } from './components/RequireRole';
import { CapacitySettings } from './pages/CapacitySettings';
import { ChangePassword } from './pages/ChangePassword';
import { Home } from './pages/Home';
import { Kitchen } from './pages/Kitchen';
import { Login } from './pages/Login';
import { NewOrder } from './pages/NewOrder';
import { OrderDetail } from './pages/OrderDetail';
import { OrderList } from './pages/OrderList';
import { Pickup } from './pages/Pickup';
import { NotFound } from './pages/NotFound';

export function App() {
  return (
    <AuthProvider>
      <BrowserRouter>
        <Routes>
          <Route element={<AppShell />}>
            <Route index element={<Home />} />
            <Route path="login" element={<Login />} />
            {/* 需要登入的頁面放在 RequireLogin 底下，沒登入會導到 /login，登入後回到原本的頁面 */}
            <Route element={<RequireLogin />}>
              <Route path="password" element={<ChangePassword />} />
              {/* 只給管理者與門市人員：師傅打開會看到「沒有權限」（API 也一樣擋下） */}
              <Route element={<RequireRole roles={['manager', 'clerk']} />}>
                <Route path="orders" element={<OrderList />} />
                <Route path="orders/new" element={<NewOrder />} />
                <Route path="orders/:id" element={<OrderDetail />} />
                <Route path="pickup" element={<Pickup />} />
              </Route>
              <Route element={<RequireRole roles={['manager', 'baker']} />}>
                <Route path="kitchen" element={<Kitchen />} />
              </Route>
              <Route element={<RequireRole roles={['manager']} />}>
                <Route path="capacity" element={<CapacitySettings />} />
              </Route>
            </Route>
            <Route path="*" element={<NotFound />} />
          </Route>
        </Routes>
      </BrowserRouter>
    </AuthProvider>
  );
}
