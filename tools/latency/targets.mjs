// Endpoints measured from the restaurant network. Health and ping endpoints only:
// no API key is sent and the response body is never read (no-cors).
export const TARGETS = [
  { id: 'gateway', group: 'FF360', label: 'بوابة النظام api.freshfriesz.com (Cloudflare)', url: 'https://api.freshfriesz.com/auth/v1/health' },
  { id: 'ops', group: 'FF360', label: 'قاعدة التشغيل مباشرة (سيدني)', url: 'https://dmduuidfvqpvmcwgoffi.supabase.co/auth/v1/health' },
  { id: 'kh', group: 'FF360', label: 'قاعدة المعرفة مباشرة (مومباي)', url: 'https://bnlwciukxfpsmdbjhclr.supabase.co/auth/v1/health' },
  { id: 'aws-mumbai', group: 'مرجع المناطق', label: 'مومباي ap-south-1', url: 'https://dynamodb.ap-south-1.amazonaws.com/ping' },
  { id: 'aws-frankfurt', group: 'مرجع المناطق', label: 'فرانكفورت eu-central-1', url: 'https://dynamodb.eu-central-1.amazonaws.com/ping' },
  { id: 'aws-singapore', group: 'مرجع المناطق', label: 'سنغافورة ap-southeast-1', url: 'https://dynamodb.ap-southeast-1.amazonaws.com/ping' },
  { id: 'aws-sydney', group: 'مرجع المناطق', label: 'سيدني ap-southeast-2', url: 'https://dynamodb.ap-southeast-2.amazonaws.com/ping' },
];
