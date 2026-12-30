import { createClient } from "npm:@supabase/supabase-js@2";
import {
  S3Client,
  PutObjectCommand,
  GetObjectCommand,
  HeadObjectCommand,
  DeleteObjectCommand,
} from "npm:@aws-sdk/client-s3";
import { getSignedUrl } from "npm:@aws-sdk/s3-request-presigner";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const allowedTypes = new Set(["application/pdf", "image/jpeg", "image/png"]);
const maxBytes = 10 * 1024 * 1024;

function respond(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });
}

function requiredEnv(name: string): string {
  const value = Deno.env.get(name);
  if (!value) throw new Error(`Missing server configuration: ${name}`);
  return value;
}

function makeS3Client() {
  const accountId = requiredEnv("R2_ACCOUNT_ID");
  return new S3Client({
    region: "auto",
    endpoint: Deno.env.get("R2_S3_ENDPOINT") || `https://${accountId}.r2.cloudflarestorage.com`,
    credentials: {
      accessKeyId: requiredEnv("R2_ACCESS_KEY_ID"),
      secretAccessKey: requiredEnv("R2_SECRET_ACCESS_KEY"),
    },
  });
}

Deno.serve(async (request) => {
  if (request.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (request.method !== "POST") return respond({ error: "Method not allowed" }, 405);

  const authorization = request.headers.get("Authorization");
  if (!authorization?.startsWith("Bearer ")) return respond({ error: "Authentication required" }, 401);

  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!supabaseUrl || !anonKey || !serviceKey) return respond({ error: "Server is not configured" }, 503);

  const userClient = createClient(supabaseUrl, anonKey, {
    global: { headers: { Authorization: authorization } },
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const { data: authData, error: authError } = await userClient.auth.getUser();
  if (authError || !authData.user) return respond({ error: "Invalid session" }, 401);

  let input: Record<string, unknown>;
  try {
    input = await request.json();
  } catch {
    return respond({ error: "Invalid JSON" }, 400);
  }
  if (!input || typeof input !== "object" || Array.isArray(input)) {
    return respond({ error: "Invalid request body" }, 400);
  }

  const bucket = Deno.env.get("R2_BUCKET");
  if (!bucket) return respond({ error: "Storage is not configured" }, 503);

  try {
    const s3 = makeS3Client();
    const adminClient = createClient(supabaseUrl, serviceKey, {
      auth: { persistSession: false, autoRefreshToken: false },
    });

    if (input.action === "download") {
      if (typeof input.document_id !== "string") return respond({ error: "document_id is required" }, 400);
      const { data: document, error } = await userClient
        .from("coa_documents")
        .select("object_key, content_type, file_size_bytes, upload_status")
        .eq("id", input.document_id)
        .maybeSingle();
      if (error || !document || document.upload_status !== "ready") {
        return respond({ error: "Document not found or access denied" }, 404);
      }
      const object = await s3.send(new HeadObjectCommand({ Bucket: bucket, Key: document.object_key }));
      if (
        object.ContentLength !== Number(document.file_size_bytes) ||
        object.ContentType !== document.content_type
      ) {
        console.error("CoA object metadata does not match its database record", input.document_id);
        return respond({ error: "Document failed storage verification" }, 409);
      }
      const url = await getSignedUrl(
        s3,
        new GetObjectCommand({ Bucket: bucket, Key: document.object_key }),
        { expiresIn: 60 },
      );
      return respond({ url, expires_in: 60 });
    }

    if (input.action === "complete") {
      if (typeof input.document_id !== "string") return respond({ error: "document_id is required" }, 400);
      const { data: document, error: documentError } = await userClient
        .from("coa_documents")
        .select("id, object_key, supplier_org_id, content_type, file_size_bytes, upload_status")
        .eq("id", input.document_id)
        .maybeSingle();
      if (documentError || !document) return respond({ error: "Document not found or access denied" }, 404);
      if (document.upload_status === "ready") return respond({ document_id: document.id, upload_status: "ready" });
      if (document.upload_status !== "pending") return respond({ error: "Upload cannot be completed" }, 409);

      const { data: membership, error: membershipError } = await userClient
        .from("memberships")
        .select("organization_id")
        .eq("organization_id", document.supplier_org_id)
        .eq("user_id", authData.user.id)
        .eq("role", "supplier")
        .maybeSingle();
      if (membershipError || !membership) return respond({ error: "Supplier membership required" }, 403);
      const { data: organization, error: organizationError } = await userClient
        .from("organizations")
        .select("kyb_status")
        .eq("id", document.supplier_org_id)
        .maybeSingle();
      if (organizationError || organization?.kyb_status !== "verified") {
        return respond({ error: "Supplier KYB must be verified" }, 403);
      }

      const object = await s3.send(new HeadObjectCommand({ Bucket: bucket, Key: document.object_key }));
      if (
        object.ContentLength !== Number(document.file_size_bytes) ||
        object.ContentType !== document.content_type
      ) {
        const { error: rejectError } = await adminClient
          .from("coa_documents")
          .update({ upload_status: "rejected" })
          .eq("id", document.id)
          .eq("upload_status", "pending");
        if (rejectError) throw rejectError;
        try {
          await s3.send(new DeleteObjectCommand({ Bucket: bucket, Key: document.object_key }));
        } catch (cleanupError) {
          console.error("Could not remove invalid CoA upload", document.id, cleanupError);
        }
        return respond({ error: "Uploaded file does not match the declared size or type" }, 400);
      }

      const { error: completeError } = await adminClient
        .from("coa_documents")
        .update({ upload_status: "ready" })
        .eq("id", document.id)
        .eq("upload_status", "pending");
      if (completeError) throw completeError;
      return respond({ document_id: document.id, upload_status: "ready" });
    }

    if (input.action !== "upload") return respond({ error: "Unsupported action" }, 400);
    const {
      organization_id,
      product_id,
      offer_id,
      file_name,
      content_type,
      file_size_bytes,
      lot_number,
      expiry_date,
    } = input;
    const validExpiryDate = expiry_date === undefined || expiry_date === null ||
      (typeof expiry_date === "string" &&
        /^\d{4}-\d{2}-\d{2}$/.test(expiry_date) &&
        !Number.isNaN(Date.parse(`${expiry_date}T00:00:00Z`)) &&
        new Date(`${expiry_date}T00:00:00Z`).toISOString().slice(0, 10) === expiry_date);
    if (
      typeof organization_id !== "string" ||
      typeof product_id !== "string" ||
      typeof file_name !== "string" ||
      typeof content_type !== "string" ||
      typeof file_size_bytes !== "number" ||
      !Number.isInteger(file_size_bytes) ||
      file_size_bytes < 1 ||
      file_size_bytes > maxBytes ||
      !allowedTypes.has(content_type) ||
      (lot_number !== undefined && lot_number !== null &&
        (typeof lot_number !== "string" || lot_number.trim().length > 128)) ||
      !validExpiryDate
    ) {
      return respond({ error: "Invalid CoA metadata or file type/size" }, 400);
    }
    const safeFileName = file_name.replaceAll("\\", "/").split("/").pop()?.trim();
    if (!safeFileName || safeFileName.length > 255 || /[\u0000-\u001f]/.test(safeFileName)) {
      return respond({ error: "Invalid file name" }, 400);
    }

    const { data: membership, error: membershipError } = await userClient
      .from("memberships")
      .select("organization_id")
      .eq("organization_id", organization_id)
      .eq("user_id", authData.user.id)
      .eq("role", "supplier")
      .maybeSingle();
    if (membershipError || !membership) return respond({ error: "Supplier membership required" }, 403);

    const { data: organization, error: organizationError } = await userClient
      .from("organizations")
      .select("kyb_status")
      .eq("id", organization_id)
      .maybeSingle();
    if (organizationError || organization?.kyb_status !== "verified") {
      return respond({ error: "Supplier KYB must be verified" }, 403);
    }

    const { data: product, error: productError } = await userClient
      .from("products")
      .select("id")
      .eq("id", product_id)
      .eq("supplier_org_id", organization_id)
      .maybeSingle();
    if (productError || !product) return respond({ error: "Product ownership could not be verified" }, 403);

    if (offer_id !== undefined && offer_id !== null) {
      if (typeof offer_id !== "string") return respond({ error: "Invalid offer_id" }, 400);
      const { data: offer, error: offerError } = await userClient
        .from("offers")
        .select("id")
        .eq("id", offer_id)
        .eq("product_id", product_id)
        .eq("supplier_org_id", organization_id)
        .maybeSingle();
      if (offerError || !offer) return respond({ error: "Offer ownership could not be verified" }, 403);
    }

    const documentId = crypto.randomUUID();
    const objectKey = `${organization_id}/${documentId}`;
    const url = await getSignedUrl(
      s3,
      new PutObjectCommand({ Bucket: bucket, Key: objectKey, ContentType: content_type }),
      { expiresIn: 60 },
    );
    const { error: insertError } = await adminClient.from("coa_documents").insert({
      id: documentId,
      supplier_org_id: organization_id,
      product_id,
      offer_id: offer_id ?? null,
      object_key: objectKey,
      file_name: safeFileName,
      lot_number: typeof lot_number === "string" ? lot_number.trim() || null : null,
      expiry_date: expiry_date ?? null,
      content_type,
      file_size_bytes,
      created_by: authData.user.id,
    });
    if (insertError) return respond({ error: "Could not register CoA document" }, 500);

    return respond({ document_id: documentId, url, method: "PUT", content_type, expires_in: 60 }, 201);
  } catch (error) {
    console.error("CoA signing failed", error);
    return respond({ error: "Could not create a signed storage URL" }, 503);
  }
});
