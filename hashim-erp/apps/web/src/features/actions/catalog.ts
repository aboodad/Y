import {
  ShoppingCart, Clock, FileText, UserPlus, HandCoins, RotateCcw, Repeat, Contact, PackagePlus, BadgePercent, Tags,
  ClipboardList, ClipboardCheck, Truck, PackageCheck, Trash2, SlidersHorizontal, Warehouse, Store, Building2, FilePlus2,
  Undo2, ArrowUpFromLine, Wallet, Banknote, FileCheck, Ticket, BadgeCheck, Landmark, Scale, Percent, TrendingUp,
  BookOpen, BookX, PenLine, CheckCheck, RefreshCw, BookMarked, ListTree, Settings2, Network, Banknote as BankIcon,
  CalendarCheck, BookCopy, Calculator, FileBarChart, Droplets, Hourglass, PieChart, BarChart3, Building, TrendingDown,
  PackageMinus, Target, Stamp, UserCog, BadgeDollarSign, HandCoins as PayIcon, Gift, GitBranch, ShieldCheck, KeyRound,
  ScrollText, Settings, CalendarClock, FileSpreadsheet, FileSignature, Coins, StickyNote, ArrowLeftRight, FileWarning,
  Briefcase, PiggyBank, CalendarRange, Fingerprint, Plane, type LucideIcon,
} from 'lucide-react'

/** نوع الإجراء: يحدد لون البطاقة وتصنيفها في شاشة «جميع الإجراءات» */
export type ActionKind = 'create' | 'approve' | 'view' | 'report'

export interface ActionItem {
  label: string
  desc: string
  to: string
  module: string
  /** الصلاحية المطلوبة في قاعدة البيانات (نفس فحص has_permission) */
  action: 'view' | 'create' | 'update' | 'delete' | 'approve' | 'cancel' | 'print' | 'export'
  kind: ActionKind
  icon: LucideIcon
}

export interface ActionGroup { title: string; items: ActionItem[] }

export const KIND_LABEL: Record<ActionKind, string> = { create: 'إنشاء', approve: 'اعتماد', view: 'متابعة', report: 'تقرير' }

/**
 * كتالوج كل العمليات في النظام. كل عنصر يظهر للمستخدم فقط إن كان دوره يملك الصلاحية المذكورة،
 * وهي نفس الصلاحية التي تفحصها دالة قاعدة البيانات المنفِّذة للعملية.
 */
export const ACTION_GROUPS: ActionGroup[] = [
  { title: 'المبيعات والعملاء', items: [
    { label: 'بيع جديد', desc: 'فتح نقطة البيع وإصدار فاتورة نقدية أو آجلة', to: '/pos', module: 'pos', action: 'create', kind: 'create', icon: ShoppingCart },
    { label: 'فتح وردية', desc: 'بدء وردية الكاشير برصيد افتتاحي', to: '/pos', module: 'shifts', action: 'create', kind: 'create', icon: Clock },
    { label: 'عرض سعر', desc: 'عرض سعر للعميل قابل للطباعة والتحويل لأمر بيع', to: '/sales-orders', module: 'sales_orders', action: 'create', kind: 'create', icon: FileSignature },
    { label: 'أوامر البيع', desc: 'متابعة الأوامر وإرسالها لنقطة البيع للتنفيذ', to: '/sales-orders', module: 'sales_orders', action: 'view', kind: 'view', icon: FileSignature },
    { label: 'إغلاق ومطابقة الورديات', desc: 'مطابقة النقدية الفعلية مع المتوقع وإغلاق الوردية', to: '/shifts', module: 'shifts', action: 'approve', kind: 'approve', icon: Clock },
    { label: 'فواتير المبيعات', desc: 'عرض الفواتير وطباعتها ومتابعة المتبقي', to: '/sales', module: 'sales', action: 'view', kind: 'view', icon: FileText },
    { label: 'إضافة عميل', desc: 'تسجيل عميل جديد مع حد الائتمان', to: '/customers', module: 'customers', action: 'create', kind: 'create', icon: UserPlus },
    { label: 'تحصيل من عميل', desc: 'سند قبض على فاتورة أو على الحساب', to: '/vouchers', module: 'vouchers', action: 'create', kind: 'create', icon: HandCoins },
    { label: 'مرتجع مبيعات', desc: 'إرجاع أصناف من فاتورة وإعادتها للمخزون', to: '/returns', module: 'returns', action: 'create', kind: 'create', icon: RotateCcw },
    { label: 'استبدال منتج', desc: 'استبدال صنف بآخر مع تسوية الفرق', to: '/exchanges/new', module: 'exchanges', action: 'create', kind: 'create', icon: Repeat },
    { label: 'كشف حساب عميل', desc: 'حركات العميل ورصيده خلال فترة', to: '/accounting/party-statement', module: 'accounting', action: 'view', kind: 'report', icon: Contact },
  ] },
  { title: 'المخزون', items: [
    { label: 'إضافة منتج', desc: 'منتج جديد بالباركود والأسعار وحد الطلب', to: '/products/new', module: 'products', action: 'create', kind: 'create', icon: PackagePlus },
    { label: 'تحديث التسعيرة', desc: 'تعديل أسعار البيع حسب دفعات الشراء', to: '/pricing', module: 'pricing', action: 'update', kind: 'create', icon: BadgePercent },
    { label: 'إدارة التصنيفات', desc: 'إضافة وتعديل تصنيفات المنتجات', to: '/categories', module: 'categories', action: 'create', kind: 'create', icon: Tags },
    { label: 'طلب بضاعة', desc: 'طلب أصناف من المخزن الرئيسي للفرع', to: '/requests/new', module: 'requests', action: 'create', kind: 'create', icon: ClipboardList },
    { label: 'اعتماد طلبات البضاعة', desc: 'مراجعة الطلبات وقبولها أو تعديلها أو رفضها', to: '/requests', module: 'requests', action: 'approve', kind: 'approve', icon: ClipboardCheck },
    { label: 'إنشاء تحويل', desc: 'تحويل بضاعة بين المخزن والفروع', to: '/transfers', module: 'transfers', action: 'create', kind: 'create', icon: Truck },
    { label: 'إصدار التحويلات', desc: 'خصم البضاعة من المصدر وإرسالها', to: '/transfers', module: 'transfers', action: 'approve', kind: 'approve', icon: Truck },
    { label: 'استلام تحويل', desc: 'تأكيد الكميات المستلمة وتسجيل الفروقات', to: '/transfers', module: 'transfers', action: 'update', kind: 'create', icon: PackageCheck },
    { label: 'بدء جرد', desc: 'جرد كامل أو جزئي لموقع', to: '/inventory/counts', module: 'stock_counts', action: 'create', kind: 'create', icon: ClipboardCheck },
    { label: 'اعتماد الجرد', desc: 'ترحيل فروقات الجرد إلى المخزون والحسابات', to: '/inventory/counts', module: 'stock_counts', action: 'approve', kind: 'approve', icon: BadgeCheck },
    { label: 'تسجيل تالف', desc: 'خصم أصناف تالفة بسبب موثّق', to: '/inventory/damaged', module: 'damaged', action: 'create', kind: 'create', icon: Trash2 },
    { label: 'تسوية مخزون', desc: 'أرصدة أول المدة، أو زيادة، أو عجز', to: '/inventory/adjustments', module: 'stock_adjustments', action: 'create', kind: 'create', icon: SlidersHorizontal },
    { label: 'المخزن الرئيسي', desc: 'الأرصدة والقيمة والأصناف المنخفضة', to: '/inventory/main', module: 'inventory', action: 'view', kind: 'view', icon: Warehouse },
    { label: 'مخزون الفروع', desc: 'أرصدة كل فرع على حدة', to: '/inventory/branches', module: 'inventory', action: 'view', kind: 'view', icon: Store },
    { label: 'الدفعات وتواريخ الانتهاء', desc: 'المنتهي والقريب من الانتهاء في كل موقع', to: '/inventory/batches', module: 'inventory', action: 'view', kind: 'report', icon: CalendarClock },
  ] },
  { title: 'المشتريات والموردون', items: [
    { label: 'إضافة مورد', desc: 'تسجيل مورد جديد وبيانات التواصل', to: '/suppliers', module: 'suppliers', action: 'create', kind: 'create', icon: Building2 },
    { label: 'أمر شراء', desc: 'طلب من المورد يُعتمد ثم يُستلم كلياً أو جزئياً', to: '/purchase-orders', module: 'purchase_orders', action: 'create', kind: 'create', icon: PackagePlus },
    { label: 'اعتماد أوامر الشراء', desc: 'اعتماد الأمر قبل استلام البضاعة', to: '/purchase-orders', module: 'purchase_orders', action: 'approve', kind: 'approve', icon: Stamp },
    { label: 'فاتورة مورد (خدمات)', desc: 'إيجار وكهرباء وصيانة على حساب المورد بالأجل', to: '/supplier-bills', module: 'supplier_bills', action: 'create', kind: 'create', icon: FileSpreadsheet },
    { label: 'فاتورة شراء', desc: 'استلام بضاعة وتسجيل فاتورة نقدية أو آجلة', to: '/purchases/new', module: 'purchases', action: 'create', kind: 'create', icon: FilePlus2 },
    { label: 'مرتجع مشتريات', desc: 'إرجاع أصناف للمورد وتخفيض رصيده', to: '/purchases/returns', module: 'purchases', action: 'update', kind: 'create', icon: Undo2 },
    { label: 'دفع لمورد', desc: 'سند صرف على فاتورة شراء أو على الحساب', to: '/vouchers', module: 'vouchers', action: 'create', kind: 'create', icon: ArrowUpFromLine },
    { label: 'كشف حساب مورد', desc: 'حركات المورد ورصيده خلال فترة', to: '/accounting/party-statement', module: 'accounting', action: 'view', kind: 'report', icon: Contact },
  ] },
  { title: 'الخزينة والمالية', items: [
    { label: 'تسجيل مصروف', desc: 'مصروف تشغيلي مع مركز التكلفة', to: '/expenses', module: 'expenses', action: 'create', kind: 'create', icon: Wallet },
    { label: 'إيراد آخر', desc: 'إيراد خارج المبيعات', to: '/other-income', module: 'income', action: 'create', kind: 'create', icon: Banknote },
    { label: 'سند قبض أو صرف', desc: 'لعميل أو مورد أو موظف أو أي حساب', to: '/vouchers', module: 'vouchers', action: 'create', kind: 'create', icon: FileCheck },
    { label: 'إلغاء سند', desc: 'إلغاء سند غير مرتبط بقيد عكسي', to: '/vouchers', module: 'vouchers', action: 'cancel', kind: 'approve', icon: FileCheck },
    { label: 'تسجيل شيك', desc: 'شيك وارد من عميل أو صادر لمورد', to: '/cheques', module: 'cheques', action: 'create', kind: 'create', icon: Ticket },
    { label: 'تحصيل أو رد شيك', desc: 'تحصيل الشيك في البنك أو تسجيل ارتداده', to: '/cheques', module: 'cheques', action: 'approve', kind: 'approve', icon: BadgeCheck },
    { label: 'إشعار مدين أو دائن', desc: 'تسوية رصيد عميل أو مورد دون حركة بضاعة', to: '/party-notes', module: 'party_notes', action: 'create', kind: 'create', icon: StickyNote },
    { label: 'تحويل بين الصناديق', desc: 'نقل نقدية بين صندوق وبنك أو فرعين', to: '/fund-transfers', module: 'fund_transfers', action: 'create', kind: 'create', icon: ArrowLeftRight },
    { label: 'صرف عهدة', desc: 'عهدة نقدية لموظف ثم تسويتها بالمصروفات', to: '/custody', module: 'custody', action: 'create', kind: 'create', icon: Briefcase },
    { label: 'تسجيل قرض', desc: 'قرض بنكي بجدول أقساط وفوائد', to: '/loans', module: 'loans', action: 'create', kind: 'create', icon: HandCoins },
    { label: 'دين معدوم أو مخصص', desc: 'إعدام دين عميل أو تكوين مخصص ديون مشكوك فيها', to: '/bad-debts', module: 'bad_debts', action: 'create', kind: 'create', icon: FileWarning },
    { label: 'الإقرار الضريبي', desc: 'احتساب ضريبة القيمة المضافة للفترة وترحيل قيد التسوية', to: '/zakat-vat', module: 'vat_returns', action: 'create', kind: 'create', icon: PiggyBank },
    { label: 'العملات وأسعار الصرف', desc: 'أسعار الصرف وإعادة تقييم الأرصدة الأجنبية', to: '/currencies', module: 'currencies', action: 'view', kind: 'view', icon: Coins },
    { label: 'الصندوق وطرق الدفع', desc: 'حركات النقدية والبنوك وأرصدتها', to: '/cashbox', module: 'cashbox', action: 'view', kind: 'view', icon: Landmark },
    { label: 'تسوية حسابات الفروع', desc: 'توريد وتسوية الأرصدة بين الفروع والإدارة', to: '/branch-accounts', module: 'branch_accounts', action: 'create', kind: 'create', icon: Scale },
    { label: 'الضرائب', desc: 'ضريبة المبيعات والمشتريات المستحقة', to: '/taxes', module: 'taxes', action: 'view', kind: 'report', icon: Percent },
    { label: 'الأرباح والخسائر', desc: 'ربحية الفترة حسب الفرع', to: '/profit-loss', module: 'profit_loss', action: 'view', kind: 'report', icon: TrendingUp },
  ] },
  { title: 'المحاسبة', items: [
    { label: 'قيد يومية يدوي', desc: 'قيد مزدوج متوازن بمركز تكلفة اختياري', to: '/accounting/journal', module: 'accounting', action: 'create', kind: 'create', icon: BookOpen },
    { label: 'عكس قيد', desc: 'تصحيح قيد بقيد عكسي مع إبقاء الأصل', to: '/accounting/journal', module: 'accounting', action: 'cancel', kind: 'approve', icon: BookX },
    { label: 'مسودة قيد', desc: 'إعداد قيد يُرحَّل بعد الاعتماد', to: '/accounting/drafts', module: 'accounting', action: 'create', kind: 'create', icon: PenLine },
    { label: 'اعتماد المسودات', desc: 'ترحيل مسودات القيود أو رفضها', to: '/accounting/drafts', module: 'accounting', action: 'approve', kind: 'approve', icon: CheckCheck },
    { label: 'القيود الدورية', desc: 'قيود تتكرر شهرياً وتشغيلها', to: '/accounting/recurring', module: 'accounting', action: 'create', kind: 'create', icon: RefreshCw },
    { label: 'مصروف مقدم / إيراد مؤجل', desc: 'توزيع المبلغ على الأشهر تلقائياً', to: '/accounting/amortization', module: 'amortization', action: 'create', kind: 'create', icon: CalendarRange },
    { label: 'القيد الافتتاحي', desc: 'أرصدة أول المدة للحسابات', to: '/accounting/opening', module: 'accounting', action: 'approve', kind: 'approve', icon: BookMarked },
    { label: 'الدليل المحاسبي', desc: 'شجرة الحسابات وإضافة حساب', to: '/accounting/chart', module: 'accounting', action: 'create', kind: 'create', icon: ListTree },
    { label: 'إعدادات الترحيل', desc: 'ربط كل عملية بحسابها في الدليل', to: '/accounting/chart', module: 'accounting', action: 'approve', kind: 'approve', icon: Settings2 },
    { label: 'مراكز التكلفة', desc: 'إنشاء مراكز التكلفة وترتيبها', to: '/accounting/cost-centers', module: 'accounting', action: 'create', kind: 'create', icon: Network },
    { label: 'التسوية البنكية', desc: 'مطابقة كشف البنك مع الدفاتر', to: '/accounting/bank-reconciliation', module: 'accounting', action: 'approve', kind: 'approve', icon: BankIcon },
    { label: 'إقفال السنة المالية', desc: 'قيد الإقفال وقفل الفترة أو إعادة الفتح', to: '/accounting/fiscal-years', module: 'accounting', action: 'approve', kind: 'approve', icon: CalendarCheck },
  ] },
  { title: 'التقارير المالية', items: [
    { label: 'دفتر الأستاذ', desc: 'حركة حساب ورصيده المتراكم', to: '/accounting/ledger', module: 'accounting', action: 'view', kind: 'report', icon: BookCopy },
    { label: 'ميزان المراجعة', desc: 'أرصدة الحسابات ومطابقة الدفاتر المساعدة', to: '/accounting/trial-balance', module: 'accounting', action: 'view', kind: 'report', icon: Calculator },
    { label: 'الميزانية العمومية', desc: 'الأصول والخصوم وحقوق الملكية', to: '/accounting/balance-sheet', module: 'accounting', action: 'view', kind: 'report', icon: FileBarChart },
    { label: 'التدفقات النقدية', desc: 'التشغيلية والاستثمارية والتمويلية', to: '/accounting/cash-flow', module: 'accounting', action: 'view', kind: 'report', icon: Droplets },
    { label: 'أعمار الديون', desc: 'مستحقات العملاء والموردين حسب المدة', to: '/accounting/aging', module: 'accounting', action: 'view', kind: 'report', icon: Hourglass },
    { label: 'تقرير مراكز التكلفة', desc: 'إيرادات ومصروفات كل مركز', to: '/accounting/cost-center-report', module: 'accounting', action: 'view', kind: 'report', icon: PieChart },
    { label: 'مركز التقارير', desc: 'تقارير المبيعات والمخزون والمالية مع التصدير', to: '/reports', module: 'reports', action: 'view', kind: 'report', icon: BarChart3 },
  ] },
  { title: 'الأصول والموازنات', items: [
    { label: 'تسجيل أصل ثابت', desc: 'أصل جديد مع طريقة الإهلاك وعمره', to: '/fixed-assets', module: 'fixed_assets', action: 'create', kind: 'create', icon: Building },
    { label: 'تشغيل الإهلاك الشهري', desc: 'ترحيل قسط الإهلاك لكل الأصول', to: '/fixed-assets', module: 'fixed_assets', action: 'approve', kind: 'approve', icon: TrendingDown },
    { label: 'بيع أو استبعاد أصل', desc: 'استبعاد الأصل واحتساب الربح أو الخسارة', to: '/fixed-assets', module: 'fixed_assets', action: 'approve', kind: 'approve', icon: PackageMinus },
    { label: 'إعداد موازنة', desc: 'موازنة شهرية لكل حساب ومركز تكلفة', to: '/budgets', module: 'budgets', action: 'create', kind: 'create', icon: Target },
    { label: 'اعتماد الموازنة', desc: 'اعتمادها ومقارنة المخطط بالفعلي', to: '/budgets', module: 'budgets', action: 'approve', kind: 'approve', icon: Stamp },
  ] },
  { title: 'الموظفون والرواتب', items: [
    { label: 'إضافة موظف', desc: 'بيانات الموظف وراتبه وفرعه', to: '/employees', module: 'employees', action: 'create', kind: 'create', icon: UserCog },
    { label: 'احتساب الرواتب', desc: 'إعداد مسير الشهر مع الإضافات والخصومات', to: '/payroll', module: 'payroll', action: 'create', kind: 'create', icon: BadgeDollarSign },
    { label: 'اعتماد وصرف الرواتب', desc: 'اعتماد المسير وصرفه وترحيل قيده', to: '/payroll', module: 'payroll', action: 'approve', kind: 'approve', icon: PayIcon },
    { label: 'احتساب العمولات', desc: 'عمولات موظفي المبيعات للشهر', to: '/commissions', module: 'commissions', action: 'create', kind: 'create', icon: Gift },
    { label: 'تسجيل الحضور', desc: 'حضور وانصراف بضغطة، وكشف يومي للمدير', to: '/hr/attendance', module: '*', action: 'view', kind: 'create', icon: Fingerprint },
    { label: 'طلب إجازة', desc: 'طلب إجازة ومتابعة الرصيد والاعتماد', to: '/hr/leaves', module: '*', action: 'view', kind: 'create', icon: Plane },
  ] },
  { title: 'الإدارة', items: [
    { label: 'إضافة فرع', desc: 'فرع أو مخزن جديد', to: '/branches', module: 'branches', action: 'create', kind: 'create', icon: GitBranch },
    { label: 'إضافة مستخدم', desc: 'حساب دخول بدور وفرع', to: '/users', module: 'users', action: 'create', kind: 'create', icon: ShieldCheck },
    { label: 'تعديل الصلاحيات', desc: 'مصفوفة صلاحيات كل دور', to: '/roles', module: 'roles', action: 'update', kind: 'approve', icon: KeyRound },
    { label: 'سجل العمليات', desc: 'من فعل ماذا ومتى', to: '/audit-log', module: 'audit', action: 'view', kind: 'view', icon: ScrollText },
    { label: 'إعدادات النظام', desc: 'بيانات الشركة والطباعة والقفل المحاسبي', to: '/settings', module: 'settings', action: 'view', kind: 'view', icon: Settings },
  ] },
]
