import { useQuery } from '@tanstack/react-query'
import { supabase } from '@/lib/supabase'
import { useAuth } from '@/hooks/useAuth'

export type UserRole = 'admin' | 'reader'

type RoleResult = {
  role: UserRole
  rolesActive: boolean
}

export function useRole(): {
  role: UserRole | null
  isAdmin: boolean
  rolesActive: boolean
  isLoading: boolean
} {
  const { session, status } = useAuth()
  const userId = session?.user.id ?? null

  const q = useQuery<RoleResult>({
    queryKey: ['user-role', userId],
    enabled: status === 'authenticated' && !!userId,
    staleTime: 60_000,
    retry: 1,
    queryFn: async () => {
      const { data, error } = await supabase.rpc('get_my_role')
      if (error) {
        // Avant l'exécution de la migration v7, la fonction RPC n'existe pas encore :
        // on conserve temporairement l'accès habituel afin d'éviter toute coupure.
        if (error.code === 'PGRST202' || error.code === '42883') {
          return { role: 'admin', rolesActive: false }
        }
        // En cas d'autre erreur, on bascule en lecture seule par prudence.
        return { role: 'reader', rolesActive: true }
      }
      return { role: data === 'admin' ? 'admin' : 'reader', rolesActive: true }
    },
  })

  const isLoading = status === 'loading' || (status === 'authenticated' && q.isLoading)
  const role = q.data?.role ?? null
  return {
    role,
    isAdmin: role === 'admin',
    rolesActive: q.data?.rolesActive ?? false,
    isLoading,
  }
}
