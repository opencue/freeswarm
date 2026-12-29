// Never cache a private response or store task details in a notification.
self.addEventListener('push',event=>{
  const message=event.data?.json()?.message || 'Frissült a futás.'
  event.waitUntil(self.registration.showNotification('Rajnapló',{body:message,icon:'/mark.svg',tag:'freeswarm'}))
})
self.addEventListener('notificationclick',event=>{
  event.notification.close()
  event.waitUntil(clients.matchAll({type:'window',includeUncontrolled:true}).then(tabs=>
    tabs.length ? tabs[0].focus() : clients.openWindow('/')))
})
