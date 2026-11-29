import matplotlib; matplotlib.use("Agg")
import matplotlib.pyplot as plt
fig=plt.figure(figsize=(0.5,0.8),dpi=150); ax=fig.add_axes([0,0,1,1]); ax.set_xlim(-1,1); ax.set_ylim(-1.6,1.2); ax.axis('off')
ax.add_patch(plt.Circle((0,0.8),0.3,fill=False,lw=1.6,color='#1B4332'))
for x,y in [((0,0),(0.5,-0.6)),((-0.7,0.7),(0.15,0.15)),((0,-0.6),(-0.6,-1.5)),((0,0.6),(-0.6,-1.5))]:
    ax.plot(x,y,color='#1B4332',lw=1.6)
fig.savefig("actor.png",transparent=True); 
