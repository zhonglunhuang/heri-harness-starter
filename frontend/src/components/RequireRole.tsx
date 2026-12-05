// 只給某些身分用的頁面：放在 <RequireLogin> 底下，身分不符就顯示「沒有權限」。
// 這只是畫面上的提示，真正的權限在伺服器端檢查（API 一樣回 403）。
import { Link, Outlet } from 'react-router-dom';
import { useAuth } from '../auth';

export function Forbidden() {
  return (
    <section>
      <h1>沒有權限</h1>
      <p>你的身分不能使用這個頁面。</p>
      <p>
        <Link to="/">回首頁</Link>
      </p>
    </section>
  );
}

export function RequireRole({ roles }: { roles: string[] }) {
  const { user } = useAuth();
  if (!user || typeof user.role !== 'string' || !roles.includes(user.role)) return <Forbidden />;
  return <Outlet />;
}
