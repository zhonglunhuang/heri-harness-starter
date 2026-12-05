// 每一頁共用的外框：頁首（專案名稱；登入後是「姓名｜修改密碼｜登出」）、功能選單（依身分）、Staging 提示條、最下面的版本（靠右）。
import { useState } from 'react';
import { Link, NavLink, Outlet, useNavigate } from 'react-router-dom';
import { useAuth } from '../auth';
import { appConfig, PROJECT_NAME } from '../config';
import { canTakeOrders } from '../orders';

export function AppShell() {
  const { user, logout } = useAuth();
  const navigate = useNavigate();
  const [leaving, setLeaving] = useState(false);

  async function onLogout() {
    setLeaving(true);
    try {
      // 先離開需要登入的頁面再登出：不然 RequireLogin 會把這一頁記成「登入後要回去的頁面」，
      // 櫃台的平板換下一個人登入時，會被帶到上一個人的頁面（例如師傅被帶到訂單詳細，看到「沒有權限」）。
      navigate('/', { replace: true });
      await logout();
      navigate('/login', { replace: true });
    } finally {
      setLeaving(false);
    }
  }

  return (
    <>
      {appConfig.appEnv === 'staging' && <div className="env-banner">測試環境：只放測試資料</div>}
      <header className="topbar">
        <Link to="/" className="brand">
          {PROJECT_NAME}
        </Link>
        <nav className="account" aria-label="帳號">
          {user ? (
            <>
              <span className="user-name">{user.name}</span>
              <span className="separator" aria-hidden="true">
                ｜
              </span>
              <Link to="/password">修改密碼</Link>
              <span className="separator" aria-hidden="true">
                ｜
              </span>
              <button type="button" className="link-button" onClick={onLogout} disabled={leaving}>
                {leaving ? '登出中…' : '登出'}
              </button>
            </>
          ) : (
            <Link to="/login">登入</Link>
          )}
        </nav>
      </header>
      {user && (canTakeOrders(user.role) || user.role === 'baker') && (
        <nav className="main-nav" aria-label="功能">
          {canTakeOrders(user.role) && (
            <>
              <NavLink to="/orders" end>
                訂單列表
              </NavLink>
              <NavLink to="/orders/new">新增訂單</NavLink>
              <NavLink to="/pickup">取貨查詢</NavLink>
            </>
          )}
          {(user.role === 'manager' || user.role === 'baker') && <NavLink to="/kitchen">製作清單</NavLink>}
          {user.role === 'manager' && <NavLink to="/capacity">產能設定</NavLink>}
        </nav>
      )}
      <main>
        <Outlet />
      </main>
      <footer className="version">版本 {appConfig.version}</footer>
    </>
  );
}
