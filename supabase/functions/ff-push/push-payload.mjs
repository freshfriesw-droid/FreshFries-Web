// LUXE-15: external push provider and lock screen receive no operational text.
const kinds=new Set(['new','assigned','driver_assigned','offer','ready','cancelled','late','message','employee_notice','addition']);
export function safePushPayload(job){
 const kind=kinds.has(job?.kind)?job.kind:'general';
 const id=String(job?.id??'');
 if(!/^[0-9]{1,20}$/.test(id))throw Error('INVALID_PUSH_JOB');
 return {type:'order-alert',kind,title:kind==='message'?'✉️ رسالة داخلية جديدة':'🍟 فريش فرايز — تنبيه جديد',body:kind==='message'?'افتح نظام فريش فرايز للاطلاع على الرسالة.':'افتح تطبيق فريش فرايز للاطلاع على التفاصيل.',tag:'ff-luxe-push-'+id,path:'./index.html'};
}
