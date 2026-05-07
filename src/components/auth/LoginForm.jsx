import { useState } from 'react';
import { useNavigate, Link, useLocation } from 'react-router-dom';
import { Input } from '@/components/ui/Input';
import { Button } from '@/components/ui/Button';
import { useAuth } from '@/contexts/AuthContext';
import { humanizeAuthError } from '@/lib/auth-errors';

export function LoginForm() {
  const navigate = useNavigate();
  const location = useLocation();
  const { signIn } = useAuth();
  const [form, setForm] = useState({ email: '', password: '' });
  const [error, setError] = useState(null);
  const [loading, setLoading] = useState(false);

  const redirectTo = location.state?.from?.pathname || '/app';

  const submit = async (e) => {
    e?.preventDefault?.();
    if (!form.email || !form.password) {
      setError("Email et mot de passe requis.");
      return;
    }
    setError(null);
    setLoading(true);
    const { error: err } = await signIn({ email: form.email, password: form.password });
    setLoading(false);
    if (err) {
      setError(humanizeAuthError(err));
      return;
    }
    navigate(redirectTo, { replace: true });
  };

  return (
    <>
      <span className="font-display font-bold text-xs tracking-[0.18em] uppercase text-akili-coral">
        Connexion
      </span>
      <h1 className="font-display font-extrabold text-[40px] tracking-[-0.03em] leading-[1.05] mt-3">
        Heureux de te{' '}
        <span
          className="bg-gradient-to-r from-akili-coral via-akili-or to-akili-coral bg-clip-text text-transparent animate-gradient-shift"
          style={{ backgroundSize: '200% 200%' }}
        >
          revoir
        </span>
        .
      </h1>
      <p className="font-sans text-[15px] text-akili-charbon-soft mt-3 leading-[1.55]">
        Reprends là où tu en étais.
      </p>

      <form onSubmit={submit} className="mt-8 flex flex-col gap-4">
        <Input
          label="Email"
          required
          type="email"
          value={form.email}
          onChange={(v) => setForm((f) => ({ ...f, email: v }))}
          placeholder="aicha@studio.io"
          autoComplete="email"
          autoFocus
          error={error}
        />

        <div>
          <Input
            label="Mot de passe"
            required
            type="password"
            value={form.password}
            onChange={(v) => setForm((f) => ({ ...f, password: v }))}
            autoComplete="current-password"
          />
          <Link to="/forgot-password" className="block text-right mt-2 font-sans text-[13px] text-akili-indigo font-medium hover:text-akili-coral transition-colors">
            Mot de passe oublié ?
          </Link>
        </div>

        <Button type="submit" variant="primary" fullWidth size="md" shape="pill" loading={loading}>
          {loading ? 'Un instant…' : 'Se connecter'}
        </Button>
      </form>
    </>
  );
}
