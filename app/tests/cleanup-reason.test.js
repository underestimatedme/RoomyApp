const test=require('node:test');
const assert=require('node:assert/strict');
const {cleanupReason}=require('../web/roomy-cleanup.js');
test('cleanup explanation uses evidence and dates without inventing unused time',()=>{
 const reason=cleanupReason({rule:'构建缓存',evidence:'缺失时由构建工具重建',mtimeDays:95,rebuild:'cheap',undo:true,risk:'green'});
 assert.equal(reason.why,'缺失时由构建工具重建');assert.match(reason.observation,/95 天/);
 assert.match(reason.impact,/重新生成|下载/);assert.match(reason.recovery,/废纸篓/);
 assert.doesNotMatch(reason.observation,/未使用/);
});
test('review items and missing evidence never become a confident junk recommendation',()=>{
 const reason=cleanupReason({rule:'模型文件',risk:'amber',rebuild:'costly',note:'可能需要重新下载',undo:true});
 assert.match(reason.why,/未提供/);assert.equal(reason.impact,'可能需要重新下载');
 assert.match(cleanupReason({risk:'lock',undo:false}).recovery,/仅供查看/);
 assert.equal(cleanupReason({}).observation,'');
});
