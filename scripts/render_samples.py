"""Render 4 short, original offline picture books using the cottage character models."""
exec(open('scripts/render_cottage.py').read().split('for i in range(3):kid')[0])
s.render.resolution_x=768
s.render.resolution_y=512
s.cycles.samples=12
s.render.film_transparent=False
cam.data.ortho_scale=7.725
root=os.environ.get("STAGE_OUTPUT","/tmp/stages")
os.makedirs(root,exist_ok=True)
for theme in range(4):
 for page in range(8):
  n=theme%3
  left=page in (0,1,4,7)
  side=1 if left else -1
  x=1.65*side
  for o in list(s.objects):
   if o.type=='MESH':
    o.location.x-=x
    o.location.z+=.12
  sky=['7dd9e3','29386d','a4dfec','29326c'][theme]
  ball(0,2,16,10,sky,4,.2)
  ball(0,-.18,10,.68,[cream,'965182','8ad981','8987c4'][theme],.3,3)
  for k in range(13):
   a=k*1.24+page*.24
   star(3.72*cos(a),3.3+1.48*sin(a),2.6,.055+.05*(k%3),cream)
  if theme==0:
   # Toothbrush and little green dino
   ball(x,1.52,.85,1.14,mint)
   ball(x,2.68,1.01,.89,'6bb84a')
   for j in [-1,0,1]:ball(x+j*.39,3.51,.17,.29,gold)
   for t in [-1,1]:
    eye(x+.4*t,2.86,-.91,.09)
    ball(x+.36*t,.54,.37,.26,mint)
   ball(x,2.37,.9,.45,'a5da5b',-.55)
   smile(x,2.35,-1.45,.23)
   u=x-side*.99
   ball(u,1.75,.115,1.15,red,-1,.14,.07*page-.28)
   for t in range(5):ball(u+.11*side+(page-4)*.07,2.45+.09*t,.24,.06,white,-1.1)
   for k in range(page+1):
    ball(x+cos(k*4)*1.33,1.75+.34*k,.15,.15,'c9f8fa',-1.2)
  elif theme==1:
   ball(x,3.56,.84,.84,'ffe580',1)
   for j in [-1,1]:eye(x+j*.27,3.68,.2,.067)
   smile(x,3.43,.15,.145)
   for j in range(3):ball(x+side*(.54*j-.4),2.88+.18*sin(j),.56,.32,'8394d0',-.12)
   if page<4:
    ball(x,.97,.35,.66,ink,0)
    for j in [-1,1]:ball(x+.51*j,.51,.18,.18,ink,-.51)
    for j in range(-4,5):ball(x+j*.155,1.05,.23,.61,'e7993c',-.3)
    star(x,1.05,-.63,.25)
   else:
    for j in [-1,1]:
     ball(x+.32*j,.75,.32,.48,red,-.35)
     ball(x+.32*j,.89,.22,.22,cream,-.6)
    star(x+.5*cos(page),1.55+.12*(page-4),-.84,.34)
  elif theme==2:
   for j in [-1,1]:
    ball(x+j*1.1,1.6,.16,1.45,'905738',1)
    ball(x+j*1.1,3.1,.62,.86,mint,1)
   for j in range(11):
    ball(x+(j-5)*.2,1.7,.24,1.26,cream,.6)
   for j in range(9):ball(x+(j-4)*.3,3.05+.25*(4-abs(j)),.32,.29,red,0)
   ball(x,1.34,.52,.89,blue,-.23,.18)
   star(x,2.57,-.3,.24)
   for k in range(1+page):ball(x+1.27*sin(k),.57+.25*k,.14,.14,[pink,gold][k%2],-.9)
  else:
   ball(x,3.9,.8,.8,'e9874f',1)
   ball(x,3.89,1.28,.12,gold,.1,.22,.24)
   z=1.02+sin(page*.43)*1.07
   for j in [-1,1]:ball(x+j*.44,z-.51,.19,.47,red,-.3,.21,-j*.48)
   ball(x,z-.88,.16,.34,gold,-.19)
   ball(x,z,.52,.92,white,-.31)
   ball(x,z+.75,.34,.38,red,-.3)
   ball(x,z+.15,.3,.3,blue,-.79)
   star(x,z+.15,-1.08,.17)
  render('sample%d-%d'%(theme,page))
