import { Link, useLocation } from 'react-router-dom'
import {
  Scale,
  LayoutDashboard,
  Users,
  UserPlus,
  Briefcase,
  Calendar as CalendarIcon,
  CheckSquare,
  DollarSign,
  FileText,
  Settings,
  History,
  MessageCircle,
  Wallet,
  Files,
  KeyRound,
  Database,
  HelpCircle,
} from 'lucide-react'
import {
  Sidebar,
  SidebarContent,
  SidebarGroup,
  SidebarGroupContent,
  SidebarHeader,
  SidebarMenu,
  SidebarMenuButton,
  SidebarMenuItem,
  useSidebar,
} from '@/components/ui/sidebar'
import { cn } from '@/lib/utils'
import useLegalStore from '@/stores/useLegalStore'
import { hasUserPermission } from '@/lib/user-permissions'

const navigation = [
  { name: 'Dashboard', href: '/', icon: LayoutDashboard },
  { name: 'Clientes', href: '/clientes', icon: Users },
  { name: 'Leads', href: '/leads', icon: UserPlus },
  { name: 'Processos', href: '/processos', icon: Briefcase },
  { name: 'Agenda', href: '/agenda', icon: CalendarIcon },
  { name: 'Tarefas', href: '/tarefas', icon: CheckSquare },
  { name: 'Financeiro', href: '/financeiro', icon: DollarSign },
  { name: 'Dashboard Financeiro', href: '/dashboard-financeiro', icon: Wallet },
  { name: 'Petições', href: '/peticoes', icon: FileText },
  { name: 'Guia do Sistema', href: '/guia', icon: HelpCircle },
  { name: 'Logs', href: '/logs', icon: History },
  { name: 'Acessos', href: '/acessos', icon: KeyRound },
  { name: 'Backups', href: '/backups', icon: Database },
  { name: 'Configurações', href: '/configuracoes', icon: Settings },
]

export default function AppSidebar() {
  const location = useLocation()
  const { state: sidebarState } = useSidebar()
  const { state: legalState } = useLegalStore()

  const mePermissions = legalState.currentUser?.permissions || null
  const myRole = legalState.currentUser?.role || ''

  const navItems = navigation.filter((item) => {
    if (
      item.name === 'Financeiro' &&
      !hasUserPermission(mePermissions, 'finance_access') &&
      !legalState.currentUser.canViewFinance
    )
      return false
    if (
      item.name === 'Dashboard Financeiro' &&
      !hasUserPermission(mePermissions, 'finance_access') &&
      !legalState.currentUser.canViewFinance &&
      myRole !== 'Admin' &&
      myRole !== 'Master'
    )
      return false
    if (
      (item.name === 'Acessos' || item.name === 'Backups' || item.name === 'Logs') &&
      !['Admin', 'ADM', 'admin', 'Master'].includes(myRole)
    )
      return false
    if (
      item.name === 'Configurações' &&
      !['Admin', 'Master'].includes(myRole) &&
      !hasUserPermission(mePermissions, 'manage_integrations')
    )
      return false
    if (item.name === 'Agenda' && !['Admin', 'Master'].includes(myRole)) return false
    return true
  })

  return (
    <Sidebar collapsible="icon" className="border-r shadow-sm">
      <SidebarHeader className="p-4 flex items-center gap-3">
        <div className="flex h-8 w-8 items-center justify-center rounded-md bg-primary text-primary-foreground shrink-0 transition-transform">
          <Scale className="h-5 w-5" />
        </div>
        <span
          className={cn(
            'font-bold text-xl text-sidebar-foreground truncate transition-opacity duration-200 tracking-tight',
            sidebarState === 'collapsed' ? 'opacity-0 hidden' : 'opacity-100',
          )}
        >
          SBJur
        </span>
      </SidebarHeader>
      <SidebarContent>
        <SidebarGroup>
          <SidebarGroupContent>
            <SidebarMenu>
              {navItems.map((item) => {
                const isActive =
                  location.pathname === item.href ||
                  (item.href !== '/' && location.pathname.startsWith(item.href))
                return (
                  <SidebarMenuItem key={item.name}>
                    <SidebarMenuButton
                      asChild
                      isActive={isActive}
                      tooltip={item.name}
                      className={cn(
                        'transition-all duration-200',
                        isActive && 'bg-sidebar-accent font-medium text-white',
                      )}
                    >
                      <Link to={item.href} className="flex items-center gap-3">
                        <item.icon className="h-5 w-5" />
                        <span>{item.name}</span>
                      </Link>
                    </SidebarMenuButton>
                  </SidebarMenuItem>
                )
              })}
            </SidebarMenu>
          </SidebarGroupContent>
        </SidebarGroup>
      </SidebarContent>
    </Sidebar>
  )
}
