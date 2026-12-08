(function(){
  var year=document.getElementById('year');
  if(year) year.textContent=new Date().getFullYear();
  var version=document.getElementById('version');
  var hint=document.getElementById('downloadHint');
  var button=document.getElementById('downloadBtn');
  fetch('/api/app-info',{cache:'no-store'}).then(function(response){
    if(!response.ok) throw new Error('App info unavailable');
    return response.json();
  }).then(function(info){
    if(version) version.textContent='Version '+(info.version||'1.0.0')+' · APK';
    if(button && !info.download_available){
      button.removeAttribute('href');
      button.style.opacity='.58';
      button.style.pointerEvents='none';
    }
    if(hint) hint.textContent=info.download_available
      ? 'Android APK · ডাউনলোড করতে বাটনে চাপ দাও'
      : 'Android APK · ডাউনলোডের জন্য প্রস্তুত হলে এখানে পাওয়া যাবে';
  }).catch(function(){});
})();