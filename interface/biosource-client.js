import { createClient } from '@supabase/supabase-js';

const supabaseUrl = import.meta.env.VITE_SUPABASE_URL;
const supabaseAnonKey = import.meta.env.VITE_SUPABASE_ANON_KEY;
let supabase = null;
let configurationError = '';
if (supabaseUrl && supabaseAnonKey) {
  try {
    supabase = createClient(supabaseUrl, supabaseAnonKey, {
      auth: {
        autoRefreshToken: true,
        detectSessionInUrl: true,
        persistSession: true
      }
    });
  } catch (error) {
    configurationError = error instanceof Error ? error.message : 'Invalid Supabase configuration.';
    console.error('Supabase client initialization failed', error);
  }
}
const isConfigured = Boolean(supabase);

function client() {
  if (!supabase) {
    throw new Error(configurationError || 'Dịch vụ tài khoản chưa được cấu hình. Vui lòng liên hệ quản trị viên.');
  }
  return supabase;
}

function resultOrThrow(result) {
  if (result.error) throw new Error(result.error.message);
  return result.data;
}

function asNumber(value, fallback = 0) {
  const parsed = Number(value);
  return Number.isFinite(parsed) ? parsed : fallback;
}

function mapDocument(document) {
  return {
    id: document.id,
    documentId: document.id,
    name: document.file_name,
    label: document.file_name,
    lotNo: document.lot_number || '',
    expiryDate: document.expiry_date || ''
  };
}

function mapOffer(offer, suppliers, documents) {
  const supplier = suppliers.get(offer.supplier_org_id) || 'Nhà cung cấp';
  const offerDocs = documents
    .filter(document => document.offer_id === offer.id && document.upload_status === 'ready')
    .map(mapDocument);

  return {
    id: offer.id,
    supplierOrgId: offer.supplier_org_id,
    supplier,
    priceVnd: asNumber(offer.price, null),
    moq: `${asNumber(offer.minimum_order_quantity)} ${offer.quantity_unit}`,
    quantityUnit: offer.quantity_unit,
    paymentTerms: offer.terms || 'Liên hệ',
    delivery: offer.lead_time_days === null ? 'Liên hệ' : `${offer.lead_time_days} ngày`,
    grade: '',
    standards: [],
    docs: offerDocs,
    docName: offerDocs[0]?.name || '',
    docLabel: offerDocs[0]?.label || ''
  };
}

function mapProduct(product, suppliers, offers, documents, currentOrganizationId) {
  const specifications = product.specifications || {};
  const productDocuments = documents
    .filter(document => document.product_id === product.id && !document.offer_id && document.upload_status === 'ready')
    .map(mapDocument);
  const productOffers = offers
    .filter(offer => offer.product_id === product.id)
    .map(offer => {
      const mapped = mapOffer(offer, suppliers, documents);
      mapped.grade = specifications.quality_grade || '';
      mapped.standards = specifications.standards || [];
      return mapped;
    });
  const ownOffer = productOffers.find(offer => offer.supplierOrgId === currentOrganizationId);
  const preferredOffer = ownOffer || productOffers[0];
  const supplier = suppliers.get(product.supplier_org_id) || 'Nhà cung cấp';
  const grade = specifications.quality_grade || '—';

  return {
    id: product.id,
    code: specifications.code || product.name.slice(0, 2).toUpperCase(),
    badgeColor: grade === 'Food Grade'
      ? 'bg-emerald-700'
      : grade === 'Pharma Grade' ? 'bg-blue-700' : 'bg-purple-700',
    name: product.name,
    sci: specifications.sci || product.name,
    vi: specifications.vi || product.description || '',
    cas: product.cas_number || '—',
    qualityGrade: grade,
    standards: specifications.standards || [],
    priceVnd: preferredOffer?.priceVnd ?? null,
    moq: preferredOffer?.moq || '1 kg',
    trend: specifications.trend || '',
    paymentTerms: preferredOffer?.paymentTerms || specifications.payment_terms || 'Liên hệ',
    delivery: preferredOffer?.delivery || specifications.delivery || 'Liên hệ',
    supplier,
    supplierOrgId: product.supplier_org_id,
    inStockLocal: specifications.in_stock_local !== false,
    poolCurrent: 0,
    poolTarget: asNumber(specifications.pool_target, 25),
    sampleAvailable: specifications.sample_available !== false,
    assay: specifications.assay || '',
    heavyMetals: specifications.heavy_metals || '',
    micro: specifications.micro || '',
    docs: productDocuments,
    competingOffers: productOffers,
    keywords: specifications.keywords || [],
    status: product.status,
    specifications
  };
}

function mapOrder(order, suppliers, logs) {
  const statusLabels = {
    requested: 'Đã gửi yêu cầu, chờ nhà cung cấp',
    accepted: 'Nhà cung cấp đã xác nhận',
    rejected: `Đã từ chối: ${order.supplier_note || ''}`.trim(),
    processing: 'Đang chuẩn bị đơn hàng',
    shipped: 'Đang vận chuyển',
    completed: 'Đã hoàn thành',
    cancelled: `Đã hủy: ${order.supplier_note || ''}`.trim()
  };
  return {
    id: order.id,
    poCode: `REQ-${order.id.slice(0, 8).toUpperCase()}`,
    buyerOrgId: order.buyer_org_id,
    supplierOrgId: order.supplier_org_id,
    buyerCompany: 'Tổ chức Buyer',
    name: order.product_name_snapshot,
    cas: order.cas_number_snapshot || '—',
    supplier: suppliers.get(order.supplier_org_id) || 'Nhà cung cấp',
    qtyKg: `${asNumber(order.quantity)} kg`,
    stageIdx: ({
      requested: 0,
      accepted: 1,
      rejected: 4,
      processing: 1,
      shipped: 2,
      completed: 3,
      cancelled: 4
    })[order.status] ?? 0,
    status: order.status,
    eta: statusLabels[order.status] || order.status,
    note: order.buyer_note || order.supplier_note || '',
    cancelReason: ['cancelled', 'rejected'].includes(order.status) ? order.supplier_note || '' : '',
    logs: logs
      .filter(log => log.entity_id === order.id)
      .map(log => ({
        by: log.actor_user_id || 'System',
        action: log.action,
        at: log.created_at
      }))
  };
}

function mapSample(sample, suppliers, logs) {
  const statusLabels = {
    requested: 'Đang chờ nhà cung cấp xác nhận',
    accepted: 'Nhà cung cấp đã xác nhận',
    rejected: 'Nhà cung cấp từ chối yêu cầu',
    shipped: 'Đang gửi mẫu',
    completed: 'Đã nhận mẫu',
    cancelled: 'Đã hủy yêu cầu'
  };
  return {
    id: `SMP-${sample.id.slice(0, 8).toUpperCase()}`,
    dbId: sample.id,
    buyerOrgId: sample.buyer_org_id,
    supplierOrgId: sample.supplier_org_id,
    productId: sample.product_id,
    buyerCompany: 'Tổ chức Buyer',
    supplier: suppliers.get(sample.supplier_org_id) || 'Nhà cung cấp',
    name: sample.product_name_snapshot,
    recipient: sample.recipient_name,
    phone: sample.recipient_phone,
    address: sample.delivery_address,
    note: sample.note || '',
    status: sample.status,
    statusLabel: statusLabels[sample.status] || sample.status,
    stageIdx: ({
      requested: 0,
      accepted: 0,
      rejected: 3,
      shipped: 1,
      completed: 2,
      cancelled: 3
    })[sample.status] ?? 0,
    cancelReason: ['rejected', 'cancelled'].includes(sample.status) ? sample.supplier_note || '' : '',
    date: sample.created_at.slice(0, 10),
    logs: logs.filter(log => log.entity_id === sample.id)
  };
}

function mapPool(pool, participants, products, totalQuantity) {
  const poolParticipants = participants.filter(participant => participant.pool_id === pool.id);
  const total = asNumber(totalQuantity);
  const ownParticipation = poolParticipants.find(participant => participant.buyer_org_id === pool.current_buyer_org_id);
  const product = products.find(item => item.id === pool.product_id);

  return {
    id: pool.id,
    poolCode: `POOL-${pool.id.slice(0, 8).toUpperCase()}`,
    productId: pool.product_id,
    buyerOrgId: pool.buyer_org_id,
    buyerCompany: 'Tổ chức Buyer',
    supplier: product?.supplier || 'Nhà cung cấp',
    name: product?.name || 'Nguyên liệu',
    cas: product?.cas || '—',
    qtyKg: `${asNumber(ownParticipation?.quantity, total)} ${pool.quantity_unit}`,
    currentQuantity: total,
    poolProgress: `${total}/${asNumber(pool.target_quantity)} ${pool.quantity_unit}`,
    targetQuantity: asNumber(pool.target_quantity),
    stageIdx: pool.status === 'closed' ? 1 : pool.status === 'cancelled' ? 2 : 0,
    status: pool.status,
    note: ownParticipation?.note || '',
    logs: []
  };
}

function quantityFromInput(value) {
  const match = String(value).trim().match(/^(\d+(?:\.\d+)?)\s*(?:kg)?$/i);
  const quantity = match ? Number(match[1]) : NaN;
  if (!Number.isFinite(quantity) || quantity <= 0) {
    throw new Error('Vui lòng nhập số lượng hợp lệ bằng kg.');
  }
  return quantity;
}

async function getCurrentUser() {
  const db = client();
  const sessionResult = await db.auth.getSession();
  const session = resultOrThrow(sessionResult)?.session;
  if (!session?.user) return null;

  const profile = resultOrThrow(await db
    .from('profiles')
    .select('full_name, phone')
    .eq('user_id', session.user.id)
    .maybeSingle());
  const memberships = resultOrThrow(await db
    .from('memberships')
    .select('organization_id, role')
    .eq('user_id', session.user.id));
  const membership = memberships?.[0];
  if (!profile || !membership) {
    throw new Error('Tài khoản chưa có hồ sơ tổ chức. Vui lòng liên hệ quản trị viên.');
  }
  const organization = resultOrThrow(await db
    .from('organizations')
    .select('id, name, tax_id, address, kyb_status')
    .eq('id', membership.organization_id)
    .maybeSingle());
  if (!organization) throw new Error('Không thể tải hồ sơ tổ chức.');

  return {
    id: session.user.id,
    email: session.user.email || '',
    role: membership.role,
    kybStatus: organization.kyb_status,
    tax: organization.tax_id,
    company: organization.name,
    name: profile.full_name,
    phone: profile.phone,
    address: organization.address,
    organizationId: organization.id
  };
}

async function listMarketplace(currentUser) {
  const db = client();
  const products = resultOrThrow(await db
    .from('products')
    .select('id, supplier_org_id, name, cas_number, description, specifications, status, created_at')
    .order('created_at', { ascending: false }));
  const productIds = products.map(product => product.id);
  const [supplierRows, offers, documents] = await Promise.all([
    db.from('catalog_suppliers').select('organization_id, supplier_name'),
    currentUser && productIds.length
      ? db.from('offers')
          .select('id, product_id, supplier_org_id, price, currency, minimum_order_quantity, quantity_unit, lead_time_days, terms, status')
          .in('product_id', productIds)
      : Promise.resolve({ data: [], error: null }),
    currentUser && productIds.length
      ? db.from('coa_documents')
          .select('id, product_id, offer_id, file_name, lot_number, expiry_date, upload_status')
          .in('product_id', productIds)
      : Promise.resolve({ data: [], error: null })
  ]);
  const supplierMap = new Map(
    resultOrThrow(supplierRows).map(row => [row.organization_id, row.supplier_name])
  );
  if (currentUser) supplierMap.set(currentUser.organizationId, currentUser.company);
  const visibleOffers = resultOrThrow(offers) || [];
  const visibleDocuments = resultOrThrow(documents) || [];

  return products
    .filter(product => product.status === 'published' || product.supplier_org_id === currentUser?.organizationId)
    .map(product => mapProduct(product, supplierMap, visibleOffers, visibleDocuments, currentUser?.organizationId));
}

async function loadWorkspace(currentUser, products) {
  if (!currentUser) {
    return {
      orders: [],
      pools: [],
      rfqs: [],
      samples: []
    };
  }

  const db = client();
  const [orderRows, poolRows, participantRows, rfqRows, quoteRows, sampleRows, supplierRows, logRows] = await Promise.all([
    db.from('orders').select('*').order('created_at', { ascending: false }),
    db.from('group_buy_pools').select('*').order('created_at', { ascending: false }),
    db.from('pool_participants').select('*'),
    db.from('rfqs').select('*').order('created_at', { ascending: false }),
    db.from('rfq_quotes')
      .select('id, rfq_id, supplier_org_id, price, currency, minimum_order_quantity, lead_time_days, terms, status'),
    db.from('sample_requests').select('*').order('created_at', { ascending: false }),
    db.from('catalog_suppliers').select('organization_id, supplier_name'),
    db.from('audit_logs').select('entity_id, actor_user_id, action, created_at').order('created_at', { ascending: true })
  ]);
  const suppliers = new Map(
    resultOrThrow(supplierRows).map(row => [row.organization_id, row.supplier_name])
  );
  suppliers.set(currentUser.organizationId, currentUser.company);
  const orders = resultOrThrow(orderRows) || [];
  const pools = resultOrThrow(poolRows) || [];
  const participants = resultOrThrow(participantRows) || [];
  const poolProgress = pools.length
    ? resultOrThrow(await db.rpc('get_group_buy_pool_progress', {
        p_pool_ids: pools.map(pool => pool.id)
      })) || []
    : [];
  const poolProgressById = new Map(poolProgress.map(item => [item.pool_id, item.total_quantity]));
  const rfqs = resultOrThrow(rfqRows) || [];
  const quotes = resultOrThrow(quoteRows) || [];
  const samples = resultOrThrow(sampleRows) || [];
  const logs = resultOrThrow(logRows) || [];

  return {
    orders: orders.map(order => mapOrder(order, suppliers, logs)),
    pools: pools.map(pool => mapPool({
      ...pool,
      current_buyer_org_id: currentUser.organizationId
    }, participants, products, poolProgressById.get(pool.id))),
    rfqs: rfqs.map(rfq => ({
      id: rfq.id,
      name: rfq.title,
      cas: rfq.specifications?.cas_number || '',
      grade: rfq.specifications?.quality_grade || '',
      qtyKg: asNumber(rfq.requested_quantity),
      quantityUnit: rfq.quantity_unit,
      deadline: rfq.deadline || '',
      quotes: quotes
        .filter(quote => quote.rfq_id === rfq.id && quote.status === 'submitted')
        .map(quote => ({
          supplier: suppliers.get(quote.supplier_org_id) || 'Nhà cung cấp',
          priceVnd: asNumber(quote.price),
          minimumOrderQuantity: quote.minimum_order_quantity === null
            ? ''
            : `${asNumber(quote.minimum_order_quantity)} ${rfq.quantity_unit}`,
          leadTimeDays: quote.lead_time_days,
          terms: quote.terms || ''
        })),
      quotesCount: quotes.filter(quote => quote.rfq_id === rfq.id && quote.status === 'submitted').length,
      status: rfq.status,
      buyerOrgId: rfq.buyer_org_id
    })),
    samples: samples.map(sample => mapSample(sample, suppliers, logs))
  };
}

async function loadSnapshot() {
  const currentUser = isConfigured ? await getCurrentUser() : null;
  const products = isConfigured ? await listMarketplace(currentUser) : [];
  const workspace = isConfigured
    ? await loadWorkspace(currentUser, products)
    : { orders: [], pools: [], rfqs: [], samples: [] };
  for (const product of products) {
    const pool = workspace.pools.find(item => item.productId === product.id && item.status === 'collecting');
    if (pool) {
      product.poolCurrent = pool.currentQuantity;
      product.poolTarget = pool.targetQuantity;
    }
  }
  return {
    currentUser,
    products,
    orders: workspace.orders,
    pools: workspace.pools,
    rfqs: workspace.rfqs,
    samples: workspace.samples
  };
}

async function signIn(email, password) {
  const db = client();
  resultOrThrow(await db.auth.signInWithPassword({ email, password }));
  return getCurrentUser();
}

async function signUp(fields) {
  const db = client();
  const result = resultOrThrow(await db.auth.signUp({
    email: fields.email,
    password: fields.password,
    options: {
      data: {
        requested_role: fields.role,
        full_name: fields.name,
        phone: fields.phone,
        organization_name: fields.company,
        tax_id: fields.tax,
        address: fields.address
      }
    }
  }));
  return {
    currentUser: result.session ? await getCurrentUser() : null,
    requiresEmailConfirmation: !result.session
  };
}

async function signOut() {
  resultOrThrow(await client().auth.signOut());
}

async function createOrder({ offerId, quantity, note }) {
  const db = client();
  return resultOrThrow(await db.from('orders').insert({
    buyer_org_id: (await getCurrentUser()).organizationId,
    offer_id: offerId,
    quantity: quantityFromInput(quantity),
    buyer_note: note || null
  }).select('id').single());
}

async function createSample({ productId, supplierOrgId, recipient, phone, address, note }) {
  const db = client();
  const user = await getCurrentUser();
  return resultOrThrow(await db.from('sample_requests').insert({
    buyer_org_id: user.organizationId,
    supplier_org_id: supplierOrgId,
    product_id: productId,
    recipient_name: recipient,
    recipient_phone: phone,
    delivery_address: address,
    note: note || null
  }).select('id').single());
}

async function joinPool({ productId, quantity, targetQuantity, quantityUnit, note }) {
  return resultOrThrow(await client().rpc('join_group_buy_pool', {
    p_product_id: productId,
    p_quantity: quantityFromInput(quantity),
    p_target_quantity: asNumber(targetQuantity, 25),
    p_quantity_unit: quantityUnit || 'kg',
    p_note: note || null
  }));
}

async function createRfq({ title, casNumber, grade, quantity, deadline }) {
  const user = await getCurrentUser();
  return resultOrThrow(await client().from('rfqs').insert({
    buyer_org_id: user.organizationId,
    title,
    specifications: { cas_number: casNumber || null, quality_grade: grade || null },
    requested_quantity: quantityFromInput(quantity),
    quantity_unit: 'kg',
    deadline: deadline || null
  }).select('id').single());
}

async function updateOrderStatus(orderId, status, note) {
  const fields = { status };
  if (note !== undefined) fields.supplier_note = note || null;
  return resultOrThrow(await client().from('orders').update(fields).eq('id', orderId).select('id'));
}

async function updateSampleStatus(sampleId, status, note) {
  const fields = { status };
  if (note !== undefined) fields.supplier_note = note || null;
  return resultOrThrow(await client().from('sample_requests').update(fields).eq('id', sampleId).select('id'));
}

async function updatePoolStatus(poolId, status) {
  return resultOrThrow(await client().from('group_buy_pools').update({ status }).eq('id', poolId).select('id'));
}

async function createProduct(product) {
  const user = await getCurrentUser();
  return resultOrThrow(await client().from('products').insert({
    supplier_org_id: user.organizationId,
    name: product.name,
    cas_number: product.casNumber,
    description: product.description || null,
    specifications: product.specifications || {},
    status: 'draft'
  }).select('id').single());
}

async function createOffer(offer) {
  const user = await getCurrentUser();
  return resultOrThrow(await client().from('offers').insert({
    product_id: offer.productId,
    supplier_org_id: user.organizationId,
    price: asNumber(offer.price),
    currency: 'VND',
    minimum_order_quantity: quantityFromInput(offer.minimumOrderQuantity),
    quantity_unit: offer.quantityUnit || 'kg',
    lead_time_days: offer.leadTimeDays || null,
    terms: offer.terms || null
  }).select('id').single());
}

async function updateProduct(productId, fields) {
  return resultOrThrow(await client().from('products').update(fields).eq('id', productId).select('id'));
}

async function updateOffer(offerId, fields) {
  return resultOrThrow(await client().from('offers').update(fields).eq('id', offerId).select('id'));
}

async function publishProduct(productId) {
  return updateProduct(productId, { status: 'published' });
}

async function uploadCoaFile({ productId, offerId, file, lotNumber, expiryDate }) {
  if (!(file instanceof File)) throw new Error('Vui lòng chọn file CoA.');
  if (file.size < 1 || file.size > 10 * 1024 * 1024) {
    throw new Error('File CoA phải có dung lượng tối đa 10 MB.');
  }
  const user = await getCurrentUser();
  const contentType = file.type || ({
    pdf: 'application/pdf',
    jpg: 'image/jpeg',
    jpeg: 'image/jpeg',
    png: 'image/png'
  })[file.name.split('.').pop()?.toLowerCase()];
  if (!contentType) throw new Error('Không xác định được định dạng file CoA.');

  const functionResult = await client().functions.invoke('coa-signed-url', {
    body: {
      action: 'upload',
      organization_id: user.organizationId,
      product_id: productId,
      offer_id: offerId || null,
      file_name: file.name,
      content_type: contentType,
      file_size_bytes: file.size,
      lot_number: lotNumber || null,
      expiry_date: expiryDate || null
    }
  });
  const signedUpload = resultOrThrow(functionResult);
  const uploadResponse = await fetch(signedUpload.url, {
    method: 'PUT',
    headers: { 'Content-Type': contentType },
    body: file
  });
  if (!uploadResponse.ok) {
    throw new Error(`Tải CoA lên kho bảo mật thất bại (HTTP ${uploadResponse.status}).`);
  }
  const completion = resultOrThrow(await client().functions.invoke('coa-signed-url', {
    body: { action: 'complete', document_id: signedUpload.document_id }
  }));
  if (completion.upload_status !== 'ready') {
    throw new Error('Kho tài liệu chưa xác nhận được file CoA.');
  }
  return completion;
}

async function getCoaDownloadUrl(documentId) {
  const data = resultOrThrow(await client().functions.invoke('coa-signed-url', {
    body: { action: 'download', document_id: documentId }
  }));
  return data.url;
}

async function createRfqQuote({ rfqId, price, minimumOrderQuantity, leadTimeDays, terms }) {
  const user = await getCurrentUser();
  return resultOrThrow(await client().from('rfq_quotes').insert({
    rfq_id: rfqId,
    supplier_org_id: user.organizationId,
    price: asNumber(price),
    currency: 'VND',
    minimum_order_quantity: quantityFromInput(minimumOrderQuantity),
    lead_time_days: leadTimeDays ? Number(leadTimeDays) : null,
    terms: terms || null
  }).select('id').single());
}

const api = {
  isConfigured,
  configurationError,
  loadSnapshot,
  signIn,
  signUp,
  signOut,
  createOrder,
  createSample,
  joinPool,
  createRfq,
  updateOrderStatus,
  updateSampleStatus,
  updatePoolStatus,
  createProduct,
  createOffer,
  updateProduct,
  updateOffer,
  publishProduct,
  uploadCoaFile,
  getCoaDownloadUrl,
  createRfqQuote
};

window.BioSourceAPI = Object.freeze(api);
if (supabase) {
  supabase.auth.onAuthStateChange(() => {
    window.dispatchEvent(new Event('biosource-auth-changed'));
  });
}
window.dispatchEvent(new Event('biosource-api-ready'));
